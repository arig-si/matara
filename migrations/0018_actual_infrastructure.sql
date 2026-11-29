-- `actual` says only what the infrastructure does (ADR-0023): the value `idle` is now `suspended` (the session says
-- idle), and the operator reports the crashes in a row. History Events keep the detail they were written with.
ALTER TABLE work_items DROP CONSTRAINT work_items_actual_check;
UPDATE work_items SET actual = 'suspended' WHERE actual = 'idle';
ALTER TABLE work_items
  ADD CONSTRAINT work_items_actual_check CHECK (actual IN ('running','waiting','suspended','stopped','crashed')),
  ADD COLUMN actual_crashes integer NOT NULL DEFAULT 0 CHECK (actual_crashes >= 0);
