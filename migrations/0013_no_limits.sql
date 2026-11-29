-- Matara no longer limits how many Work Items a Station has in handoff or in work, so nothing waits in a queue:
-- whoever runs the Stations decides what runs when. Items that were queued start, each with the History Event the
-- start would have written.
CREATE TEMP TABLE unqueued ON COMMIT DROP AS
  SELECT id, work_order_id, attempt, supplying_station_id, state AS was,
         row_number() OVER (ORDER BY created_at, id) AS n
  FROM work_items WHERE state IN ('queued_for_handoff','queued_for_work');

INSERT INTO history_events (seq, at, kind, actor_kind, actor_name, work_order_id, work_item_id, target_station_id,
    from_state, to_state, attempt, detail)
  SELECT (SELECT last FROM history_seq WHERE id = 1) + n, now(),
         CASE was WHEN 'queued_for_work' THEN 'started' ELSE 'handoff_started' END, 'system', 'Matara',
         work_order_id, id, supplying_station_id, was,
         CASE was WHEN 'queued_for_work' THEN 'in_work' ELSE 'in_handoff' END, attempt, '{}'::jsonb
  FROM unqueued;
UPDATE history_seq SET last = last + (SELECT count(*) FROM unqueued) WHERE id = 1;
UPDATE work_items w
  SET state = CASE u.was WHEN 'queued_for_work' THEN 'in_work' ELSE 'in_handoff' END,
      state_changed_at = now(), updated_at = now()
  FROM unqueued u WHERE w.id = u.id;

ALTER TABLE work_items DROP CONSTRAINT work_items_state_check;
ALTER TABLE work_items ADD CONSTRAINT work_items_state_check CHECK (state IN ('in_handoff','pushed_back','in_work',
  'in_review','paused','accepted','cancelled'));

ALTER TABLE stations DROP COLUMN work_limit, DROP COLUMN handoff_limit;
