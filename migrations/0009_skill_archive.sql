DELETE FROM skills;
UPDATE stations SET skills = '{}' WHERE skills <> '{}';
DROP TABLE skill_files;

ALTER TABLE skills
  ADD COLUMN floor_id uuid NOT NULL,
  ADD COLUMN archive_sha256 text NOT NULL,
  ADD FOREIGN KEY (floor_id, archive_sha256) REFERENCES files (floor_id, sha256);
CREATE INDEX skills_archive ON skills (floor_id, archive_sha256);
