-- Floor grants (ADR-0024). An admin grants a Service Account with a role (never a Station Worker: the app refuses
-- one) one Floor for one purpose: `runs` (the operator: it reads which Work Items of the Floor should have a runner
-- and reports their `actual`) or `serves` (floor-services: it gets Station Worker tokens for the Floor's Stations).
-- One grant per account and Floor; granting again changes the purpose. The scope that uses each purpose,
-- `runs:report` or `stations:serve`, joins the closed set of token scopes.
CREATE TABLE floor_grants (
  service_account_id uuid NOT NULL REFERENCES service_accounts,
  floor_id uuid NOT NULL REFERENCES floors,
  purpose text NOT NULL CHECK (purpose IN ('runs','serves')),
  created_by_kind text NOT NULL CHECK (created_by_kind IN ('user','service_account')),
  created_by_id uuid NOT NULL,
  created_at timestamptz NOT NULL,
  updated_at timestamptz NOT NULL,
  PRIMARY KEY (service_account_id, floor_id)
);
CREATE INDEX floor_grants_floor ON floor_grants (floor_id);

-- The runs list of a Floor (`GET /floors/{id}/runs`) finds the Floor's Work Orders by their root rows (children carry
-- no `floor_id`), then their items through `work_items_tree`.
CREATE INDEX work_items_floor_root ON work_items (floor_id, id) WHERE parent_id IS NULL;

ALTER TABLE api_tokens DROP CONSTRAINT api_tokens_scopes_check;
ALTER TABLE api_tokens ADD CONSTRAINT api_tokens_scopes_check CHECK (cardinality(scopes) > 0
  AND scopes <@ ARRAY['read','work','outcomes:write','floors:write','admin','runs:report','stations:serve']);
