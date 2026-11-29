-- What runs the Floor, keyed by component name (`docker`, ...). Opaque to Matara: it stores and returns the object and
-- never reads inside it; each supervisor reads its own key.
ALTER TABLE floor_revisions
  ADD COLUMN runtime jsonb NOT NULL DEFAULT '{}' CHECK (jsonb_typeof(runtime) = 'object');
