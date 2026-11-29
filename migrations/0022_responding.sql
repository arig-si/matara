-- Whether runners respond (ADR-0026). Each Floor's floor-services sends one heartbeat as itself, listing the runners
-- that beat to it since its last one. Matara keeps what it heard in two tables of their own, `floor_links` and
-- `runners_heard`, so a heartbeat never waits behind a transaction that holds a Floor or a Work Order lock; they
-- carry no foreign keys for the same reason (a key check would share-lock the locked row). Matara alone decides that
-- a runner it should hear is silent: it records `not_responding_*` on the item, asks for a new run (`wanted_run`)
-- and counts those asks in a row (`silences`); 3 in a row hold the item (`held_kind` `not_responding`) until an
-- explicit act.
CREATE TABLE floor_links (
  floor_id uuid PRIMARY KEY,
  heard_at timestamptz,
  up_since timestamptz,
  down_since timestamptz
);

CREATE TABLE runners_heard (
  work_item_id uuid PRIMARY KEY,
  at timestamptz NOT NULL,
  run integer CHECK (run >= 0)
);

ALTER TABLE work_items
  ADD COLUMN not_responding_at timestamptz,
  ADD COLUMN not_responding_run integer CHECK (not_responding_run >= 0),
  ADD COLUMN not_responding_heard_at timestamptz,
  ADD COLUMN not_responding_after integer CHECK (not_responding_after >= 1),
  ADD COLUMN wanted_run integer NOT NULL DEFAULT 0 CHECK (wanted_run >= 0),
  ADD COLUMN silences integer NOT NULL DEFAULT 0 CHECK (silences >= 0),
  ADD CONSTRAINT work_items_not_responding CHECK ((not_responding_at IS NULL) = (not_responding_run IS NULL));

-- the sweep reads only the items wanted and reported running
CREATE INDEX work_items_responding ON work_items (work_order_id) WHERE wanted = 'running' AND actual = 'running';

ALTER TABLE work_items DROP CONSTRAINT work_items_wanted_reason_check;
ALTER TABLE work_items ADD CONSTRAINT work_items_wanted_reason_check CHECK (wanted_reason IN ('question','customer',
  'budget','held_gave_up','held_crashes','held_not_responding'));
ALTER TABLE work_items DROP CONSTRAINT work_items_held_kind_check;
ALTER TABLE work_items ADD CONSTRAINT work_items_held_kind_check CHECK (held_kind IN ('gave_up','crashes',
  'not_responding'));

ALTER TABLE history_events DROP CONSTRAINT history_events_kind_check;
ALTER TABLE history_events ADD CONSTRAINT history_events_kind_check CHECK (kind IN ('submitted','created','started',
  'returned','accepted','rejected','paused','resumed','budget_changed','work_order_changed','spend_reported',
  'profile_changed','question_asked','question_answered','question_closed','cursor_moved','repository_created',
  'handoff_started','pushed_back','committed','amended','cancelled','wanted_changed','actual_changed',
  'session_changed','retried','not_responding'));
