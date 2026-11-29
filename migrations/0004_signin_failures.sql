-- Failed password sign-ins per login email, for the sign-in throttle (SPEC §7.1, MATARA_SIGNIN_MAX_ATTEMPTS per 15 min).
CREATE TABLE signin_failures (
  login_email text NOT NULL CHECK (char_length(login_email) <= 320),
  failed_at timestamptz NOT NULL
);
CREATE INDEX signin_failures_email ON signin_failures (login_email, failed_at);

-- Reuse detection beyond one rotation (ADR-0008): the hashes of the last rotated-out refresh tokens before the
-- previous one, newest first.
ALTER TABLE sessions ADD COLUMN older_refresh_token_hashes bytea[] NOT NULL DEFAULT '{}';
