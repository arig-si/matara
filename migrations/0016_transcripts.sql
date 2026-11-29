-- The transcript of a Work Item's sessions: JSON lines its supplying Station's runner sends at the end of each
-- turn, kept in the order they came, with the attempt the runner ran for. Not append-only: a transcript holds
-- everything the agent read, so it must be deletable later. Work Items are never deleted, so the foreign key
-- to them stays as it is.
CREATE TABLE transcript_parts (
  seq bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  work_item_id uuid NOT NULL REFERENCES work_items,
  attempt int NOT NULL,
  turn int NOT NULL CHECK (turn >= 0),
  body text NOT NULL CHECK (octet_length(body) BETWEEN 1 AND 1048576),
  size int NOT NULL CHECK (size >= 1),
  -- Which runner file the part is from and where in it: a part sent again is kept once.
  file_id uuid,
  start_offset bigint CHECK (start_offset >= 0),
  service_account_id uuid NOT NULL REFERENCES service_accounts,
  created_at timestamptz NOT NULL,
  UNIQUE (work_item_id, file_id, start_offset)
);
CREATE INDEX transcript_parts_item ON transcript_parts (work_item_id, attempt, seq);

-- What a Spend Report was spent on, as its runner reports it; null for reports filed without it.
ALTER TABLE spend_reports
  ADD COLUMN input_tokens bigint CHECK (input_tokens >= 0),
  ADD COLUMN output_tokens bigint CHECK (output_tokens >= 0),
  ADD COLUMN cache_read_tokens bigint CHECK (cache_read_tokens >= 0),
  ADD COLUMN cache_write_tokens bigint CHECK (cache_write_tokens >= 0),
  ADD COLUMN model text CHECK (char_length(model) BETWEEN 1 AND 200);
