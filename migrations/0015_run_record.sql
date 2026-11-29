-- The run record of a Work Item (ADR-0022): `wanted`, what Matara wants of the runner of its supplying Station,
-- worked out by Matara (domain::run::wanted), and `actual`, what the infrastructure reports happens. Matara
-- enforces neither. Each change is a History Event: `wanted_changed`, `actual_changed`.
ALTER TABLE work_items
  ADD COLUMN wanted text CHECK (wanted IN ('running','idle','stopped')),
  ADD COLUMN wanted_question_id uuid REFERENCES questions,
  ADD COLUMN wanted_since timestamptz,
  ADD COLUMN actual text CHECK (actual IN ('running','waiting','idle','stopped','crashed')),
  ADD COLUMN actual_waiting_for text CHECK (char_length(actual_waiting_for) BETWEEN 1 AND 200),
  ADD COLUMN actual_reason text CHECK (char_length(actual_reason) BETWEEN 1 AND 2000),
  ADD COLUMN actual_since timestamptz,
  ADD CONSTRAINT work_items_actual_waiting_for CHECK ((actual IS NOT DISTINCT FROM 'waiting') = (actual_waiting_for IS NOT NULL)),
  ADD CONSTRAINT work_items_actual_reported CHECK ((actual IS NULL) = (actual_since IS NULL)),
  ADD CONSTRAINT work_items_actual_reason CHECK (actual IS NOT NULL OR actual_reason IS NULL);

-- The items that exist now: a copy of domain::run::wanted as of this migration. No History Event is written for
-- them; their record starts here.
UPDATE work_items w SET wanted_question_id = q.id, wanted_since = GREATEST(w.state_changed_at, q.created_at)
  FROM (SELECT DISTINCT ON (q.work_item_id) q.work_item_id, q.id, q.created_at
          FROM questions q JOIN work_items i ON i.id = q.work_item_id
         WHERE q.state = 'open' AND q.wait AND q.asked_by_station_id = i.supplying_station_id
         ORDER BY q.work_item_id, q.created_at, q.id) q
 WHERE w.id = q.work_item_id AND w.state NOT IN ('accepted','cancelled');
UPDATE work_items SET
  wanted = CASE
    WHEN state IN ('accepted','cancelled') THEN 'stopped'
    WHEN state IN ('pushed_back','in_review','paused') THEN 'idle'
    WHEN wanted_question_id IS NOT NULL THEN 'idle'
    ELSE 'running' END,
  wanted_since = COALESCE(wanted_since, state_changed_at);

ALTER TABLE work_items ALTER COLUMN wanted SET NOT NULL, ALTER COLUMN wanted_since SET NOT NULL;

ALTER TABLE history_events DROP CONSTRAINT history_events_kind_check;
ALTER TABLE history_events ADD CONSTRAINT history_events_kind_check CHECK (kind IN ('submitted','created','started',
  'returned','accepted','rejected','paused','resumed','budget_changed','work_order_changed','spend_reported',
  'profile_changed','question_asked','question_answered','question_closed','cursor_moved','repository_created',
  'handoff_started','pushed_back','committed','amended','cancelled','wanted_changed','actual_changed'));
