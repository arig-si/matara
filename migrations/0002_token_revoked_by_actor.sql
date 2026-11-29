-- Who revoked an API Token is an Actor like every other actor column: admin Service Accounts may revoke tokens
-- (SPEC §3.2 RevokeAnyToken, ADR-0015), so `revoked_by_user_id` becomes the pair `revoked_by_kind` / `revoked_by_id`
-- (no FK, like created_by_*). Existing rows keep their user.
ALTER TABLE api_tokens
  ADD COLUMN revoked_by_kind text CHECK (revoked_by_kind IN ('user','service_account')),
  ADD COLUMN revoked_by_id uuid;
UPDATE api_tokens SET revoked_by_kind = 'user', revoked_by_id = revoked_by_user_id WHERE revoked_by_user_id IS NOT NULL;
ALTER TABLE api_tokens
  DROP COLUMN revoked_by_user_id,
  ADD CONSTRAINT api_tokens_revoked_by_pair CHECK ((revoked_by_kind IS NULL) = (revoked_by_id IS NULL));
