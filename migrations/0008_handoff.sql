ALTER TABLE work_items DROP CONSTRAINT work_items_state_check;
UPDATE work_items SET state = 'queued_for_work' WHERE state = 'queued';
ALTER TABLE work_items ADD CONSTRAINT work_items_state_check CHECK (state IN ('queued_for_handoff','in_handoff',
  'pushed_back','queued_for_work','in_work','in_review','paused','accepted'));
ALTER TABLE work_items
  ADD COLUMN commitment text CHECK (char_length(commitment) <= 100000),
  ADD COLUMN push_back_round int NOT NULL DEFAULT 0 CHECK (push_back_round >= 0);

ALTER TABLE stations
  ADD COLUMN handoff_limit int NOT NULL DEFAULT 1 CHECK (handoff_limit >= 1);

ALTER TABLE floor_revisions
  ADD COLUMN handoff_rounds int NOT NULL DEFAULT 5 CHECK (handoff_rounds >= 0);

ALTER TABLE history_events DROP CONSTRAINT history_events_kind_check;
ALTER TABLE history_events ADD CONSTRAINT history_events_kind_check CHECK (kind IN ('submitted','created','started',
  'returned','accepted','rejected','paused','resumed','budget_changed','work_order_changed','spend_reported',
  'profile_changed','question_asked','question_answered','question_closed','cursor_moved','repository_created',
  'handoff_started','pushed_back','committed','amended'));
