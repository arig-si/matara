ALTER TABLE stations
  ADD COLUMN title text CHECK (char_length(title) <= 200),
  ADD COLUMN job text CHECK (char_length(job) <= 500),
  ADD COLUMN prompt text CHECK (char_length(prompt) <= 10000),
  ADD COLUMN profiles jsonb NOT NULL DEFAULT '[]' CHECK (jsonb_typeof(profiles) = 'array');

ALTER TABLE work_items
  ADD COLUMN profile text CHECK (profile ~ '^[a-z][a-z0-9-]{0,63}$');

ALTER TABLE history_events DROP CONSTRAINT history_events_kind_check;
ALTER TABLE history_events ADD CONSTRAINT history_events_kind_check CHECK (kind IN ('submitted','created','started',
  'returned','accepted','rejected','paused','resumed','budget_changed','work_order_changed','spend_reported',
  'profile_changed','question_asked','question_answered','question_closed'));

CREATE TABLE questions (
  id uuid PRIMARY KEY,
  work_item_id uuid NOT NULL REFERENCES work_items,
  work_order_id uuid NOT NULL REFERENCES work_items,
  asked_by_station_id uuid NOT NULL REFERENCES stations,
  asked_by_service_account_id uuid NOT NULL REFERENCES service_accounts,
  asked_to_kind text NOT NULL CHECK (asked_to_kind IN ('station','user','service_account')),
  asked_to_station_id uuid REFERENCES stations,
  asked_to_user_id uuid REFERENCES users,
  asked_to_service_account_id uuid REFERENCES service_accounts,
  text text NOT NULL CHECK (char_length(text) BETWEEN 1 AND 20000),
  wait boolean NOT NULL,
  regarding_id uuid REFERENCES questions,
  state text NOT NULL CHECK (state IN ('open','answered','closed')),
  answer text CHECK (char_length(answer) BETWEEN 1 AND 20000),
  answered_by_kind text CHECK (answered_by_kind IN ('user','service_account')),
  answered_by_id uuid,
  answered_by_station_id uuid REFERENCES stations,
  answered_at timestamptz,
  closed_at timestamptz,
  created_at timestamptz NOT NULL,
  updated_at timestamptz NOT NULL,
  CHECK ((asked_to_kind = 'station') = (asked_to_station_id IS NOT NULL)),
  CHECK ((asked_to_kind = 'user') = (asked_to_user_id IS NOT NULL)),
  CHECK ((asked_to_kind = 'service_account') = (asked_to_service_account_id IS NOT NULL)),
  CHECK ((state = 'answered') = (answer IS NOT NULL)),
  CHECK ((answer IS NULL) = (answered_at IS NULL)),
  CHECK ((answer IS NULL) = (answered_by_kind IS NULL)),
  CHECK ((answered_by_kind IS NULL) = (answered_by_id IS NULL)),
  CHECK ((state = 'closed') = (closed_at IS NOT NULL))
);
CREATE INDEX questions_item ON questions (work_item_id, created_at, id);
CREATE INDEX questions_open ON questions (work_item_id) WHERE state = 'open';
CREATE INDEX questions_regarding ON questions (regarding_id) WHERE regarding_id IS NOT NULL;
