ALTER TABLE work_items
  ADD COLUMN cursor bigint NOT NULL DEFAULT 0 CHECK (cursor >= 0);

ALTER TABLE history_events DROP CONSTRAINT history_events_kind_check;
ALTER TABLE history_events ADD CONSTRAINT history_events_kind_check CHECK (kind IN ('submitted','created','started',
  'returned','accepted','rejected','paused','resumed','budget_changed','work_order_changed','spend_reported',
  'profile_changed','question_asked','question_answered','question_closed','cursor_moved','repository_created'));

CREATE TABLE repositories (
  id uuid PRIMARY KEY,
  work_order_id uuid NOT NULL REFERENCES work_items,
  name text NOT NULL CHECK (name ~ '^[A-Za-z0-9][A-Za-z0-9_-]{0,62}$'),
  deliverable boolean NOT NULL,
  created_at timestamptz NOT NULL,
  UNIQUE (work_order_id, name)
);
