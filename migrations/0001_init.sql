-- Matara schema, SPEC §2 (ADR-0003, ADR-0007, ADR-0010). Forward-only: never edit a shipped migration.
-- Enums are text + CHECK; money is bigint; texts mirror the §1.2 limits as a second line of defence.
-- Who created / last changed: (kind, id) pairs without FK (SPEC §2, "Who created / last changed").

-- ---------------------------------------------------------------- 2.1 Accounts
CREATE TABLE users (
  id uuid PRIMARY KEY,
  name text NOT NULL CHECK (char_length(name) BETWEEN 1 AND 200),
  email text CHECK (char_length(email) <= 320),
  role text NOT NULL CHECK (role IN ('owner','admin','member','viewer')),
  status text NOT NULL DEFAULT 'active' CHECK (status IN ('active','deactivated')),
  created_by_kind text CHECK (created_by_kind IN ('user','service_account')),
  created_by_id uuid,
  updated_by_kind text CHECK (updated_by_kind IN ('user','service_account')),
  updated_by_id uuid,
  created_at timestamptz NOT NULL,
  updated_at timestamptz NOT NULL,
  CHECK ((created_by_kind IS NULL) = (created_by_id IS NULL)),
  CHECK ((updated_by_kind IS NULL) = (updated_by_id IS NULL))
);
CREATE UNIQUE INDEX users_one_owner ON users ((true)) WHERE role = 'owner';
CREATE INDEX users_name ON users (name, id);
CREATE INDEX users_role ON users (role, name, id);

CREATE TABLE password_credentials (
  id uuid PRIMARY KEY,
  user_id uuid NOT NULL UNIQUE REFERENCES users,
  login_email text NOT NULL CHECK (login_email = lower(login_email)),
  password_hash text NOT NULL,
  changed_at timestamptz NOT NULL,
  created_at timestamptz NOT NULL,
  updated_at timestamptz NOT NULL
);
CREATE UNIQUE INDEX password_credentials_login_email ON password_credentials (login_email);

CREATE TABLE external_identities (
  id uuid PRIMARY KEY,
  user_id uuid NOT NULL REFERENCES users,
  issuer text NOT NULL CHECK (char_length(issuer) <= 2048),
  subject text NOT NULL CHECK (char_length(subject) <= 255),
  last_claims jsonb NOT NULL,
  last_login_at timestamptz NOT NULL,
  created_at timestamptz NOT NULL,
  updated_at timestamptz NOT NULL,
  UNIQUE (issuer, subject)
);
CREATE INDEX external_identities_user ON external_identities (user_id, created_at, id);

CREATE TABLE sessions (
  id uuid PRIMARY KEY,
  user_id uuid NOT NULL REFERENCES users,
  method text NOT NULL CHECK (method IN ('password','oidc')),
  external_identity_id uuid REFERENCES external_identities,
  provider_sid text CHECK (char_length(provider_sid) <= 255),
  provider_refresh_token bytea,
  id_token_hint bytea,
  refresh_token_hash bytea NOT NULL,
  previous_refresh_token_hash bytea,
  expires_at timestamptz NOT NULL,
  absolute_expires_at timestamptz NOT NULL,
  revoked_at timestamptz,
  created_at timestamptz NOT NULL,
  updated_at timestamptz NOT NULL,
  CHECK ((method = 'oidc') = (external_identity_id IS NOT NULL)),
  CHECK (expires_at <= absolute_expires_at)
);
CREATE UNIQUE INDEX sessions_refresh ON sessions (refresh_token_hash);
CREATE INDEX sessions_user ON sessions (user_id) WHERE revoked_at IS NULL;
CREATE INDEX sessions_provider_sid ON sessions (provider_sid) WHERE provider_sid IS NOT NULL;
CREATE INDEX sessions_external_identity ON sessions (external_identity_id);

CREATE TABLE oidc_login_attempts (
  state text PRIMARY KEY,
  nonce text NOT NULL,
  pkce_verifier text NOT NULL,
  purpose text NOT NULL CHECK (purpose IN ('sign_in','link')),
  link_user_id uuid REFERENCES users,
  return_to text,
  expires_at timestamptz NOT NULL,
  created_at timestamptz NOT NULL
);

-- ---------------------------------------------------------------- 2.2 Floors
-- Circular references (floors <-> floor_revisions <-> station_groups <-> stations) are added by ALTER TABLE below.
CREATE TABLE floors (
  id uuid PRIMARY KEY,
  name text NOT NULL UNIQUE CHECK (char_length(name) BETWEEN 1 AND 200),
  default_revision_id uuid NOT NULL,
  created_by_kind text NOT NULL CHECK (created_by_kind IN ('user','service_account')),
  created_by_id uuid NOT NULL,
  updated_by_kind text CHECK (updated_by_kind IN ('user','service_account')),
  updated_by_id uuid,
  created_at timestamptz NOT NULL,
  updated_at timestamptz NOT NULL,
  CHECK ((updated_by_kind IS NULL) = (updated_by_id IS NULL))
);
CREATE INDEX floors_name ON floors (name, id);

CREATE TABLE floor_revisions (
  id uuid PRIMARY KEY,
  floor_id uuid NOT NULL REFERENCES floors,
  number int NOT NULL CHECK (number >= 1),
  from_revision_id uuid REFERENCES floor_revisions,
  top_group_id uuid NOT NULL,
  frozen_at timestamptz,
  created_by_kind text NOT NULL CHECK (created_by_kind IN ('user','service_account')),
  created_by_id uuid NOT NULL,
  updated_by_kind text CHECK (updated_by_kind IN ('user','service_account')),
  updated_by_id uuid,
  created_at timestamptz NOT NULL,
  updated_at timestamptz NOT NULL,
  UNIQUE (floor_id, number),
  CHECK ((updated_by_kind IS NULL) = (updated_by_id IS NULL))
);
-- from_revision_id belongs to the same floor: enforced in app.
CREATE INDEX floor_revisions_from ON floor_revisions (from_revision_id, floor_id, number);

CREATE TABLE station_groups (
  id uuid PRIMARY KEY,
  floor_revision_id uuid NOT NULL REFERENCES floor_revisions,
  name text NOT NULL CHECK (name ~ '^[a-z][a-z0-9-]{0,63}$'),
  parent_group_id uuid REFERENCES station_groups,
  root_station_id uuid,
  position int NOT NULL DEFAULT 0 CHECK (position >= 0),
  created_by_kind text CHECK (created_by_kind IN ('user','service_account')),
  created_by_id uuid,
  updated_by_kind text CHECK (updated_by_kind IN ('user','service_account')),
  updated_by_id uuid,
  created_at timestamptz NOT NULL,
  updated_at timestamptz NOT NULL,
  UNIQUE (floor_revision_id, name),
  CHECK ((created_by_kind IS NULL) = (created_by_id IS NULL)),
  CHECK ((updated_by_kind IS NULL) = (updated_by_id IS NULL))
);
CREATE UNIQUE INDEX station_groups_one_top ON station_groups (floor_revision_id) WHERE parent_group_id IS NULL;
CREATE INDEX station_groups_children ON station_groups (parent_group_id, position, name, id);

CREATE TABLE stations (
  id uuid PRIMARY KEY,
  group_id uuid NOT NULL REFERENCES station_groups,
  floor_revision_id uuid NOT NULL REFERENCES floor_revisions,
  name text NOT NULL CHECK (name ~ '^[a-z][a-z0-9-]{0,63}$'),
  work_limit int CHECK (work_limit >= 1),
  position int NOT NULL DEFAULT 0 CHECK (position >= 0),
  created_by_kind text CHECK (created_by_kind IN ('user','service_account')),
  created_by_id uuid,
  updated_by_kind text CHECK (updated_by_kind IN ('user','service_account')),
  updated_by_id uuid,
  created_at timestamptz NOT NULL,
  updated_at timestamptz NOT NULL,
  UNIQUE (floor_revision_id, name),
  UNIQUE (id, group_id),
  CHECK ((created_by_kind IS NULL) = (created_by_id IS NULL)),
  CHECK ((updated_by_kind IS NULL) = (updated_by_id IS NULL))
);
CREATE INDEX stations_group ON stations (group_id, position, name, id);

ALTER TABLE floors ADD CONSTRAINT floors_default_revision_fk
  FOREIGN KEY (default_revision_id) REFERENCES floor_revisions DEFERRABLE INITIALLY DEFERRED;
ALTER TABLE floor_revisions ADD CONSTRAINT floor_revisions_top_group_fk
  FOREIGN KEY (top_group_id) REFERENCES station_groups DEFERRABLE INITIALLY DEFERRED;
-- The root Station of a group belongs to that group (composite FK; NULL root skips the check).
ALTER TABLE station_groups ADD CONSTRAINT station_groups_root_station_fk
  FOREIGN KEY (root_station_id, id) REFERENCES stations (id, group_id) DEFERRABLE INITIALLY DEFERRED;

-- ---------------------------------------------------------------- 2.1 Service Accounts and API Tokens (need stations)
CREATE TABLE service_accounts (
  id uuid PRIMARY KEY,
  name text NOT NULL UNIQUE CHECK (char_length(name) BETWEEN 1 AND 200),
  station_id uuid REFERENCES stations,
  role text CHECK (role IN ('admin','member','viewer')),
  status text NOT NULL DEFAULT 'active' CHECK (status IN ('active','deactivated')),
  created_by_kind text NOT NULL CHECK (created_by_kind IN ('user','service_account')),
  created_by_id uuid NOT NULL,
  updated_by_kind text CHECK (updated_by_kind IN ('user','service_account')),
  updated_by_id uuid,
  created_at timestamptz NOT NULL,
  updated_at timestamptz NOT NULL,
  CHECK ((station_id IS NULL) = (role IS NOT NULL)),
  CHECK ((updated_by_kind IS NULL) = (updated_by_id IS NULL))
);
CREATE INDEX service_accounts_station ON service_accounts (station_id) WHERE station_id IS NOT NULL;

CREATE TABLE api_tokens (
  id uuid PRIMARY KEY,
  user_id uuid REFERENCES users,
  service_account_id uuid REFERENCES service_accounts,
  name text NOT NULL CHECK (char_length(name) BETWEEN 1 AND 200),
  scopes text[] NOT NULL CHECK (cardinality(scopes) > 0
    AND scopes <@ ARRAY['read','work','outcomes:write','floors:write','admin']),
  prefix text NOT NULL UNIQUE CHECK (char_length(prefix) = 16),
  secret_hash bytea NOT NULL,
  expires_at timestamptz,
  revoked_at timestamptz,
  revoked_by_user_id uuid REFERENCES users,
  last_used_at timestamptz,
  created_by_kind text NOT NULL CHECK (created_by_kind IN ('user','service_account')),
  created_by_id uuid NOT NULL,
  created_at timestamptz NOT NULL,
  updated_at timestamptz NOT NULL,
  CHECK ((user_id IS NULL) <> (service_account_id IS NULL))
);
CREATE INDEX api_tokens_user ON api_tokens (user_id, created_at DESC, id DESC);
CREATE INDEX api_tokens_sa ON api_tokens (service_account_id, created_at DESC, id DESC);

-- ---------------------------------------------------------------- 2.3 Work
CREATE TABLE outcomes (
  id uuid PRIMARY KEY,
  name text NOT NULL CHECK (char_length(name) BETWEEN 1 AND 200),
  now text CHECK (char_length(now) <= 200),
  description text CHECK (char_length(description) <= 100000),
  created_by_kind text NOT NULL CHECK (created_by_kind IN ('user','service_account')),
  created_by_id uuid NOT NULL,
  updated_by_kind text CHECK (updated_by_kind IN ('user','service_account')),
  updated_by_id uuid,
  created_at timestamptz NOT NULL,
  updated_at timestamptz NOT NULL,
  CHECK ((updated_by_kind IS NULL) = (updated_by_id IS NULL))
);
CREATE INDEX outcomes_name ON outcomes (name, id);

CREATE TABLE work_items (
  id uuid PRIMARY KEY,
  work_order_id uuid NOT NULL REFERENCES work_items,
  parent_id uuid REFERENCES work_items,
  depth int NOT NULL CHECK (depth >= 0),
  path uuid[] NOT NULL,
  title text NOT NULL CHECK (char_length(title) BETWEEN 1 AND 1000),
  request text NOT NULL CHECK (char_length(request) BETWEEN 1 AND 100000),
  acceptance text CHECK (char_length(acceptance) <= 100000),
  requesting_station_id uuid REFERENCES stations,
  supplying_station_id uuid NOT NULL REFERENCES stations,
  budget_nano bigint NOT NULL CHECK (budget_nano > 0),
  state text NOT NULL CHECK (state IN ('queued','in_work','in_review','paused','accepted')),
  attempt int NOT NULL DEFAULT 1 CHECK (attempt >= 1),
  result text CHECK (char_length(result) <= 100000),
  own_spend_nano bigint NOT NULL DEFAULT 0 CHECK (own_spend_nano >= 0),
  spent_nano bigint NOT NULL DEFAULT 0 CHECK (spent_nano >= own_spend_nano),
  state_changed_at timestamptz NOT NULL,
  -- Work Order only:
  floor_id uuid REFERENCES floors,
  floor_revision_id uuid REFERENCES floor_revisions,
  submitted_by_user_id uuid REFERENCES users,
  submitted_by_service_account_id uuid REFERENCES service_accounts,
  requester_user_id uuid REFERENCES users,
  outcome_id uuid REFERENCES outcomes,
  due_on date,
  created_by_service_account_id uuid REFERENCES service_accounts,
  created_at timestamptz NOT NULL,
  updated_at timestamptz NOT NULL,
  CHECK ((parent_id IS NULL) = (id = work_order_id)),
  CHECK ((parent_id IS NULL) = (requesting_station_id IS NULL)),
  CHECK ((parent_id IS NULL) = (floor_revision_id IS NOT NULL AND floor_id IS NOT NULL)),
  CHECK (parent_id IS NOT NULL
    OR ((submitted_by_user_id IS NULL) <> (submitted_by_service_account_id IS NULL))),
  CHECK (parent_id IS NULL
    OR (requester_user_id IS NULL AND outcome_id IS NULL AND due_on IS NULL))
);
CREATE INDEX work_items_order_created ON work_items (created_at DESC, id DESC) WHERE parent_id IS NULL;
CREATE INDEX work_items_tree ON work_items (work_order_id, created_at, id);
CREATE INDEX work_items_path ON work_items (work_order_id, path);
CREATE INDEX work_items_parent ON work_items (parent_id, created_at, id);
CREATE INDEX work_items_supplier_state ON work_items (supplying_station_id, state, created_at, id);
CREATE INDEX work_items_requester ON work_items (requesting_station_id, created_at, id);
CREATE INDEX work_items_outcome ON work_items (outcome_id) WHERE outcome_id IS NOT NULL;

CREATE TABLE work_item_verifies (
  verifier_id uuid NOT NULL REFERENCES work_items,
  verified_id uuid NOT NULL REFERENCES work_items,
  PRIMARY KEY (verifier_id, verified_id)
);
CREATE INDEX work_item_verifies_verified ON work_item_verifies (verified_id, verifier_id);

CREATE TABLE rejections (
  id uuid PRIMARY KEY,
  work_item_id uuid NOT NULL REFERENCES work_items,
  attempt int NOT NULL,
  reason text NOT NULL CHECK (char_length(reason) BETWEEN 1 AND 100000),
  actor_kind text NOT NULL,
  actor_user_id uuid,
  actor_service_account_id uuid,
  actor_station_id uuid,
  at timestamptz NOT NULL,
  created_at timestamptz NOT NULL,
  updated_at timestamptz NOT NULL,
  UNIQUE (work_item_id, attempt)
);
CREATE INDEX rejections_item ON rejections (work_item_id, at, id);
CREATE INDEX rejections_at ON rejections (at, id);

CREATE TABLE attachments (
  id uuid PRIMARY KEY,
  work_item_id uuid NOT NULL REFERENCES work_items,
  attached_on text NOT NULL CHECK (attached_on IN ('create','return')),
  attempt int NOT NULL,
  label text NOT NULL CHECK (char_length(label) BETWEEN 1 AND 200),
  url text NOT NULL CHECK (char_length(url) <= 2048),
  ordinal int NOT NULL,
  created_at timestamptz NOT NULL,
  updated_at timestamptz NOT NULL
);
CREATE INDEX attachments_item ON attachments (work_item_id, created_at, ordinal, id);

CREATE TABLE spend_reports (
  id uuid PRIMARY KEY,
  work_item_id uuid NOT NULL REFERENCES work_items,
  amount_nano bigint NOT NULL CHECK (amount_nano > 0),
  service_account_id uuid NOT NULL REFERENCES service_accounts,
  at timestamptz NOT NULL,
  created_at timestamptz NOT NULL,
  updated_at timestamptz NOT NULL
);
CREATE INDEX spend_reports_item ON spend_reports (work_item_id, at, id);
CREATE INDEX spend_reports_at ON spend_reports (at, id);

-- ---------------------------------------------------------------- 2.4 History and infrastructure
CREATE TABLE history_seq (
  id smallint PRIMARY KEY CHECK (id = 1),
  last bigint NOT NULL
);
INSERT INTO history_seq (id, last) VALUES (1, 0);

CREATE TABLE history_events (
  seq bigint PRIMARY KEY,
  at timestamptz NOT NULL,
  kind text NOT NULL CHECK (kind IN ('submitted','created','started','returned','accepted','rejected','paused',
    'resumed','budget_changed','work_order_changed','spend_reported')),
  actor_kind text NOT NULL CHECK (actor_kind IN ('user','service_account','system')),
  actor_user_id uuid REFERENCES users,
  actor_service_account_id uuid REFERENCES service_accounts,
  actor_station_id uuid REFERENCES stations,
  actor_name text NOT NULL,
  work_order_id uuid NOT NULL REFERENCES work_items,
  work_item_id uuid NOT NULL REFERENCES work_items,
  target_station_id uuid REFERENCES stations,
  target_floor_revision_id uuid REFERENCES floor_revisions,
  from_state text,
  to_state text,
  attempt int NOT NULL,
  detail jsonb NOT NULL DEFAULT '{}',
  CHECK ((actor_kind = 'user') = (actor_user_id IS NOT NULL)),
  CHECK ((actor_kind = 'service_account') = (actor_service_account_id IS NOT NULL))
);
CREATE INDEX history_events_order ON history_events (work_order_id, seq);
CREATE INDEX history_events_item ON history_events (work_item_id, seq);

CREATE TABLE idempotency_keys (
  actor_key text NOT NULL,
  key text NOT NULL,
  fingerprint bytea NOT NULL,
  response_status smallint NOT NULL,
  response_body jsonb,
  created_at timestamptz NOT NULL,
  expires_at timestamptz NOT NULL,
  PRIMARY KEY (actor_key, key)
);
CREATE INDEX idempotency_keys_expiry ON idempotency_keys (expires_at);

-- Append-only (defence in depth; the app has no UPDATE/DELETE for these).
CREATE FUNCTION matara_append_only() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  RAISE EXCEPTION '% is append-only', TG_TABLE_NAME USING ERRCODE = 'integrity_constraint_violation';
END $$;
CREATE TRIGGER spend_reports_append_only BEFORE UPDATE OR DELETE ON spend_reports
  FOR EACH ROW EXECUTE FUNCTION matara_append_only();
CREATE TRIGGER history_events_append_only BEFORE UPDATE OR DELETE ON history_events
  FOR EACH ROW EXECUTE FUNCTION matara_append_only();
