CREATE TABLE files (
  floor_id uuid NOT NULL REFERENCES floors,
  sha256 text NOT NULL CHECK (sha256 ~ '^[0-9a-f]{64}$'),
  size bigint NOT NULL CHECK (size >= 0),
  media_type text NOT NULL CHECK (char_length(media_type) BETWEEN 3 AND 255),
  created_by_kind text NOT NULL CHECK (created_by_kind IN ('user','service_account')),
  created_by_id uuid NOT NULL,
  created_at timestamptz NOT NULL,
  PRIMARY KEY (floor_id, sha256)
);

CREATE TABLE skills (
  id uuid PRIMARY KEY,
  floor_revision_id uuid NOT NULL REFERENCES floor_revisions,
  name text NOT NULL CHECK (name ~ '^[a-z][a-z0-9-]{0,63}$'),
  created_by_kind text NOT NULL CHECK (created_by_kind IN ('user','service_account')),
  created_by_id uuid NOT NULL,
  updated_by_kind text CHECK (updated_by_kind IN ('user','service_account')),
  updated_by_id uuid,
  created_at timestamptz NOT NULL,
  updated_at timestamptz NOT NULL,
  UNIQUE (floor_revision_id, name)
);

CREATE TABLE skill_files (
  skill_id uuid NOT NULL REFERENCES skills ON DELETE CASCADE,
  path text NOT NULL CHECK (char_length(path) BETWEEN 1 AND 512),
  floor_id uuid NOT NULL,
  sha256 text NOT NULL,
  PRIMARY KEY (skill_id, path),
  FOREIGN KEY (floor_id, sha256) REFERENCES files (floor_id, sha256)
);
CREATE INDEX skill_files_file ON skill_files (floor_id, sha256);

ALTER TABLE stations
  ADD COLUMN skills text[] NOT NULL DEFAULT '{}';

ALTER TABLE attachments
  ALTER COLUMN url DROP NOT NULL,
  ADD COLUMN file_floor_id uuid,
  ADD COLUMN file_sha256 text,
  ADD FOREIGN KEY (file_floor_id, file_sha256) REFERENCES files (floor_id, sha256),
  ADD CHECK ((file_floor_id IS NULL) = (file_sha256 IS NULL)),
  ADD CHECK ((url IS NULL) <> (file_sha256 IS NULL));
CREATE INDEX attachments_file ON attachments (file_floor_id, file_sha256) WHERE file_sha256 IS NOT NULL;
