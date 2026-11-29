-- The session of a Work Item (ADR-0023): what the runner of the supplying Station reports about the inner process
-- (a turn in flight, nothing to do, waiting until a time, retrying, given up). Matara records it and enforces
-- nothing from it. Each change is a History Event, `session_changed`. `actual_run` is the generation the operator
-- stamps on its `running` reports; `session_run` is the one the runner stamps on a session report.
ALTER TABLE work_items
  ADD COLUMN session_status text CHECK (session_status IN ('working','idle','waiting','retrying','gave_up')),
  ADD COLUMN session_waiting_for text CHECK (char_length(session_waiting_for) BETWEEN 1 AND 200),
  ADD COLUMN session_until timestamptz,
  ADD COLUMN session_reason text CHECK (char_length(session_reason) BETWEEN 1 AND 2000),
  ADD COLUMN session_retry integer CHECK (session_retry >= 1),
  ADD COLUMN session_retries integer,
  ADD COLUMN session_turn integer CHECK (session_turn >= 1),
  ADD COLUMN session_run integer CHECK (session_run >= 0),
  ADD COLUMN session_since timestamptz,
  ADD COLUMN actual_run integer NOT NULL DEFAULT 0 CHECK (actual_run >= 0),
  ADD CONSTRAINT work_items_session_reported CHECK ((session_status IS NULL) = (session_since IS NULL)),
  ADD CONSTRAINT work_items_session_waiting_for CHECK ((session_status IS NOT DISTINCT FROM 'waiting') = (session_waiting_for IS NOT NULL)),
  ADD CONSTRAINT work_items_session_until CHECK (
    (session_until IS NULL OR session_status IN ('waiting','retrying'))
    AND (session_status IS DISTINCT FROM 'retrying' OR session_until IS NOT NULL)),
  ADD CONSTRAINT work_items_session_reason CHECK (
    (session_reason IS NULL OR session_status IN ('idle','waiting','retrying','gave_up'))
    AND (session_status IS DISTINCT FROM 'gave_up' OR session_reason IS NOT NULL)),
  ADD CONSTRAINT work_items_session_retry CHECK (
    (session_status IS NOT DISTINCT FROM 'retrying') = (session_retry IS NOT NULL)
    AND (session_retry IS NULL) = (session_retries IS NULL)
    AND (session_retries IS NULL OR session_retries >= session_retry));

ALTER TABLE history_events DROP CONSTRAINT history_events_kind_check;
ALTER TABLE history_events ADD CONSTRAINT history_events_kind_check CHECK (kind IN ('submitted','created','started',
  'returned','accepted','rejected','paused','resumed','budget_changed','work_order_changed','spend_reported',
  'profile_changed','question_asked','question_answered','question_closed','cursor_moved','repository_created',
  'handoff_started','pushed_back','committed','amended','cancelled','wanted_changed','actual_changed',
  'session_changed'));
