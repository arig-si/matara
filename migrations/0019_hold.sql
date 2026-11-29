-- Holds and retry (ADR-0023). `wanted_reason` says why `wanted` is not `running`. A hold (`held_kind`, with the text
-- `held_detail` that tells the reader why) is set when the runner reports `gave_up` or the operator reports 3 more
-- crashes in a row than at the last explicit act, and cleared only by an explicit act: `retry`, `amend`, `reject` or
-- `cancel`. `held_cleared_at` is the time of that act; `held_crash_base` the crash count then, so an old report or an
-- old count cannot hold the item again.
ALTER TABLE work_items
  ADD COLUMN wanted_reason text CHECK (wanted_reason IN ('question','customer','budget','held_gave_up','held_crashes')),
  ADD COLUMN held_kind text CHECK (held_kind IN ('gave_up','crashes')),
  ADD COLUMN held_detail text CHECK (char_length(held_detail) BETWEEN 1 AND 2000),
  ADD COLUMN held_cleared_at timestamptz,
  ADD COLUMN held_crash_base integer NOT NULL DEFAULT 0 CHECK (held_crash_base >= 0),
  ADD CONSTRAINT work_items_held CHECK ((held_kind IS NULL) = (held_detail IS NULL));

-- The items that exist now: a copy of domain::run::wanted as of this migration. No History Event is written for
-- them. The crashes counted so far are not held against them, and a `gave_up` session still on an open item holds it.
UPDATE work_items SET held_crash_base = actual_crashes;
UPDATE work_items SET held_kind = 'gave_up', held_detail = session_reason
 WHERE session_status = 'gave_up' AND state NOT IN ('accepted','cancelled');
UPDATE work_items SET
  wanted = CASE
    WHEN state IN ('accepted','cancelled') THEN 'stopped'
    WHEN state IN ('pushed_back','in_review','paused') THEN 'idle'
    WHEN held_kind IS NOT NULL THEN 'idle'
    WHEN wanted_question_id IS NOT NULL THEN 'idle'
    ELSE 'running' END,
  wanted_reason = CASE
    WHEN state IN ('accepted','cancelled') THEN NULL
    WHEN state IN ('pushed_back','in_review') THEN 'customer'
    WHEN state = 'paused' THEN 'budget'
    WHEN held_kind = 'gave_up' THEN 'held_gave_up'
    WHEN wanted_question_id IS NOT NULL THEN 'question'
    ELSE NULL END;

ALTER TABLE history_events DROP CONSTRAINT history_events_kind_check;
ALTER TABLE history_events ADD CONSTRAINT history_events_kind_check CHECK (kind IN ('submitted','created','started',
  'returned','accepted','rejected','paused','resumed','budget_changed','work_order_changed','spend_reported',
  'profile_changed','question_asked','question_answered','question_closed','cursor_moved','repository_created',
  'handoff_started','pushed_back','committed','amended','cancelled','wanted_changed','actual_changed',
  'session_changed','retried'));
