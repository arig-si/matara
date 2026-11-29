-- Stored idempotent responses are sealed (XChaCha20-Poly1305 under their own HKDF sub-key, the Actor key and the
-- Idempotency-Key as associated data), so a database reader sees no token secret, email or name. The table holds
-- only rows of the last idempotency TTL: they are dropped, and a retry of such a request runs again.
DELETE FROM idempotency_keys;
ALTER TABLE idempotency_keys DROP COLUMN response_body;
ALTER TABLE idempotency_keys ADD COLUMN response_body bytea;
