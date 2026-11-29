-- Skill names every session of the Revision's Stations loads first. Opaque to Matara: a Revision Skill or a
-- harness built-in; the runner skips a name the Station lacks.
ALTER TABLE floor_revisions
  ADD COLUMN load_on_start text[] NOT NULL DEFAULT '{}';
