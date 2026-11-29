-- A Work Item may be cancelled by its requester: a second final State next to 'accepted'.
ALTER TABLE work_items DROP CONSTRAINT work_items_state_check;
ALTER TABLE work_items ADD CONSTRAINT work_items_state_check CHECK (state IN ('queued_for_handoff','in_handoff',
  'pushed_back','queued_for_work','in_work','in_review','paused','accepted','cancelled'));

ALTER TABLE history_events DROP CONSTRAINT history_events_kind_check;
ALTER TABLE history_events ADD CONSTRAINT history_events_kind_check CHECK (kind IN ('submitted','created','started',
  'returned','accepted','rejected','paused','resumed','budget_changed','work_order_changed','spend_reported',
  'profile_changed','question_asked','question_answered','question_closed','cursor_moved','repository_created',
  'handoff_started','pushed_back','committed','amended','cancelled'));
