//! Sessions, sign-in failures, OIDC login attempts and External Identities (SPEC §2.1, ADR-0008).

use crate::domain::ids::Uuid;
use sqlx::{FromRow, PgConnection};
use time::{Duration, OffsetDateTime};

/// A Session joined with its User, as the page layer needs it.
#[derive(Debug, Clone, FromRow)]
pub struct SessionRow {
    pub id: Uuid,
    pub user_id: Uuid,
    pub method: String,
    pub external_identity_id: Option<Uuid>,
    pub provider_sid: Option<String>,
    pub provider_refresh_token: Option<Vec<u8>>,
    pub id_token_hint: Option<Vec<u8>>,
    pub refresh_token_hash: Vec<u8>,
    pub previous_refresh_token_hash: Option<Vec<u8>>,
    pub expires_at: OffsetDateTime,
    pub absolute_expires_at: OffsetDateTime,
    pub revoked_at: Option<OffsetDateTime>,
    pub user_role: String,
    pub user_status: String,
}

macro_rules! select_sessions {
    ($tail:literal) => {
        concat!(
            "SELECT s.id, s.user_id, s.method, s.external_identity_id, s.provider_sid, s.provider_refresh_token, \
             s.id_token_hint, s.refresh_token_hash, s.previous_refresh_token_hash, s.expires_at, \
             s.absolute_expires_at, s.revoked_at, u.role AS user_role, u.status AS user_status \
             FROM sessions s JOIN users u ON u.id = s.user_id ",
            $tail
        )
    };
}

pub async fn get(conn: &mut PgConnection, id: Uuid) -> Result<Option<SessionRow>, sqlx::Error> {
    sqlx::query_as(select_sessions!("WHERE s.id = $1"))
        .bind(id)
        .fetch_optional(conn)
        .await
}

/// The Session whose current refresh hash is `hash`, or else the one that rotated it out (a reuse).
/// The Session row, locked until the transaction ends: serialises refreshes of one Session.
pub async fn get_for_update(
    conn: &mut PgConnection,
    id: Uuid,
) -> Result<Option<SessionRow>, sqlx::Error> {
    sqlx::query_as(select_sessions!("WHERE s.id = $1 FOR UPDATE OF s"))
        .bind(id)
        .fetch_optional(conn)
        .await
}

pub async fn find_by_refresh(
    conn: &mut PgConnection,
    hash: &[u8],
) -> Result<Option<SessionRow>, sqlx::Error> {
    sqlx::query_as(select_sessions!(
        "WHERE s.refresh_token_hash = $1 OR s.previous_refresh_token_hash = $1 \
         OR $1 = ANY (s.older_refresh_token_hashes) \
         ORDER BY (s.refresh_token_hash = $1) DESC LIMIT 1"
    ))
    .bind(hash)
    .fetch_optional(conn)
    .await
}

pub struct NewSession<'a> {
    pub id: Uuid,
    pub user_id: Uuid,
    pub external_identity_id: Option<Uuid>,
    pub provider_sid: Option<&'a str>,
    pub provider_refresh_token: Option<&'a [u8]>,
    pub id_token_hint: Option<&'a [u8]>,
    pub refresh_token_hash: &'a [u8],
    pub expires_at: OffsetDateTime,
    pub absolute_expires_at: OffsetDateTime,
    pub now: OffsetDateTime,
}

pub async fn insert(conn: &mut PgConnection, s: &NewSession<'_>) -> Result<(), sqlx::Error> {
    sqlx::query(
        "INSERT INTO sessions (id, user_id, method, external_identity_id, provider_sid, provider_refresh_token, \
         id_token_hint, refresh_token_hash, expires_at, absolute_expires_at, created_at, updated_at) \
         VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $11)",
    )
    .bind(s.id)
    .bind(s.user_id)
    .bind(if s.external_identity_id.is_some() { "oidc" } else { "password" })
    .bind(s.external_identity_id)
    .bind(s.provider_sid)
    .bind(s.provider_refresh_token)
    .bind(s.id_token_hint)
    .bind(s.refresh_token_hash)
    .bind(s.expires_at)
    .bind(s.absolute_expires_at)
    .bind(s.now)
    .execute(conn)
    .await?;
    Ok(())
}

/// Rotate the refresh token, compare-and-set on the hash the caller presented. `false` when another request
/// rotated it first. `provider_refresh_token` replaces the stored one when given.
pub async fn rotate(
    conn: &mut PgConnection,
    id: Uuid,
    old_hash: &[u8],
    new_hash: &[u8],
    expires_at: OffsetDateTime,
    provider_refresh_token: Option<&[u8]>,
    now: OffsetDateTime,
) -> Result<bool, sqlx::Error> {
    let done = sqlx::query(
        "UPDATE sessions SET older_refresh_token_hashes = \
           (array_remove(ARRAY[previous_refresh_token_hash], NULL) || older_refresh_token_hashes)[1:4], \
         previous_refresh_token_hash = refresh_token_hash, refresh_token_hash = $3, \
         expires_at = $4, provider_refresh_token = COALESCE($5, provider_refresh_token), updated_at = $6 \
         WHERE id = $1 AND refresh_token_hash = $2 AND revoked_at IS NULL",
    )
    .bind(id)
    .bind(old_hash)
    .bind(new_hash)
    .bind(expires_at)
    .bind(provider_refresh_token)
    .bind(now)
    .execute(conn)
    .await?;
    Ok(done.rows_affected() == 1)
}

/// Revoke a Session and tell every instance. A revoked Session stays revoked.
pub async fn revoke(
    conn: &mut PgConnection,
    id: Uuid,
    now: OffsetDateTime,
) -> Result<(), sqlx::Error> {
    let done = sqlx::query(
        "UPDATE sessions SET revoked_at = $2, updated_at = $2 WHERE id = $1 AND revoked_at IS NULL",
    )
    .bind(id)
    .bind(now)
    .execute(&mut *conn)
    .await?;
    if done.rows_affected() == 1 {
        sqlx::query("SELECT pg_notify($1, $2)")
            .bind(super::tokens::REVOKED_CHANNEL)
            .bind(format!("session:{id}"))
            .execute(conn)
            .await?;
    }
    Ok(())
}

// ---------------------------------------------------------------- sign-in throttle

pub const THROTTLE_WINDOW: Duration = Duration::minutes(15);

/// Record a sign-in attempt and return how many (this one included) the email had in the window. Recorded before
/// the password is checked, so parallel guesses cannot all slip under the limit. Old rows are dropped.
pub async fn record_attempt(
    conn: &mut PgConnection,
    login_email: &str,
    now: OffsetDateTime,
) -> Result<i64, sqlx::Error> {
    sqlx::query("DELETE FROM signin_failures WHERE failed_at <= $1")
        .bind(now - THROTTLE_WINDOW)
        .execute(&mut *conn)
        .await?;
    sqlx::query("INSERT INTO signin_failures (login_email, failed_at) VALUES ($1, $2)")
        .bind(login_email)
        .bind(now)
        .execute(&mut *conn)
        .await?;
    sqlx::query_scalar(
        "SELECT count(*) FROM signin_failures WHERE login_email = $1 AND failed_at > $2",
    )
    .bind(login_email)
    .bind(now - THROTTLE_WINDOW)
    .fetch_one(conn)
    .await
}

/// A successful sign-in is not a failure: take its attempt back.
pub async fn forget_attempt(
    conn: &mut PgConnection,
    login_email: &str,
    at: OffsetDateTime,
) -> Result<(), sqlx::Error> {
    sqlx::query(
        "DELETE FROM signin_failures WHERE ctid IN \
         (SELECT ctid FROM signin_failures WHERE login_email = $1 AND failed_at = $2 LIMIT 1)",
    )
    .bind(login_email)
    .bind(at)
    .execute(conn)
    .await?;
    Ok(())
}

// ---------------------------------------------------------------- password credentials

#[derive(Debug, Clone, FromRow)]
pub struct Credential {
    pub user_id: Uuid,
    pub password_hash: String,
    pub user_status: String,
}

pub async fn credential_by_email(
    conn: &mut PgConnection,
    login_email: &str,
) -> Result<Option<Credential>, sqlx::Error> {
    sqlx::query_as(
        "SELECT p.user_id, p.password_hash, u.status AS user_status FROM password_credentials p \
         JOIN users u ON u.id = p.user_id WHERE p.login_email = $1",
    )
    .bind(login_email)
    .fetch_optional(conn)
    .await
}

// ---------------------------------------------------------------- OIDC login attempts

#[derive(Debug, Clone, FromRow)]
pub struct Attempt {
    pub nonce: String,
    pub pkce_verifier: String,
    pub purpose: String,
    pub link_user_id: Option<Uuid>,
    pub return_to: Option<String>,
}

pub struct NewAttempt<'a> {
    pub state: &'a str,
    pub nonce: &'a str,
    pub pkce_verifier: &'a str,
    pub purpose: &'a str,
    pub link_user_id: Option<Uuid>,
    pub return_to: Option<&'a str>,
    pub now: OffsetDateTime,
}

pub const ATTEMPT_TTL: Duration = Duration::minutes(10);

pub async fn insert_attempt(
    conn: &mut PgConnection,
    a: &NewAttempt<'_>,
) -> Result<(), sqlx::Error> {
    sqlx::query("DELETE FROM oidc_login_attempts WHERE expires_at <= $1")
        .bind(a.now)
        .execute(&mut *conn)
        .await?;
    sqlx::query(
        "INSERT INTO oidc_login_attempts (state, nonce, pkce_verifier, purpose, link_user_id, return_to, expires_at, created_at) \
         VALUES ($1, $2, $3, $4, $5, $6, $7, $8)",
    )
    .bind(a.state)
    .bind(a.nonce)
    .bind(a.pkce_verifier)
    .bind(a.purpose)
    .bind(a.link_user_id)
    .bind(a.return_to)
    .bind(a.now + ATTEMPT_TTL)
    .bind(a.now)
    .execute(conn)
    .await?;
    Ok(())
}

/// Single use: the attempt is deleted as it is read; expired ones are not returned.
pub async fn take_attempt(
    conn: &mut PgConnection,
    state: &str,
    now: OffsetDateTime,
) -> Result<Option<Attempt>, sqlx::Error> {
    sqlx::query_as(
        "DELETE FROM oidc_login_attempts WHERE state = $1 AND expires_at > $2 \
         RETURNING nonce, pkce_verifier, purpose, link_user_id, return_to",
    )
    .bind(state)
    .bind(now)
    .fetch_optional(conn)
    .await
}

// ---------------------------------------------------------------- External Identities and Users from OIDC

#[derive(Debug, Clone, FromRow)]
pub struct Identity {
    pub id: Uuid,
    pub user_id: Uuid,
}

pub async fn find_identity(
    conn: &mut PgConnection,
    issuer: &str,
    subject: &str,
) -> Result<Option<Identity>, sqlx::Error> {
    sqlx::query_as("SELECT id, user_id FROM external_identities WHERE issuer = $1 AND subject = $2")
        .bind(issuer)
        .bind(subject)
        .fetch_optional(conn)
        .await
}

pub async fn insert_identity(
    conn: &mut PgConnection,
    id: Uuid,
    user_id: Uuid,
    issuer: &str,
    subject: &str,
    claims: &serde_json::Value,
    now: OffsetDateTime,
) -> Result<(), sqlx::Error> {
    sqlx::query(
        "INSERT INTO external_identities (id, user_id, issuer, subject, last_claims, last_login_at, created_at, updated_at) \
         VALUES ($1, $2, $3, $4, $5, $6, $6, $6)",
    )
    .bind(id)
    .bind(user_id)
    .bind(issuer)
    .bind(subject)
    .bind(claims)
    .bind(now)
    .execute(conn)
    .await?;
    Ok(())
}

pub async fn touch_identity(
    conn: &mut PgConnection,
    id: Uuid,
    claims: &serde_json::Value,
    now: OffsetDateTime,
) -> Result<(), sqlx::Error> {
    sqlx::query("UPDATE external_identities SET last_claims = $2, last_login_at = $3, updated_at = $3 WHERE id = $1")
        .bind(id)
        .bind(claims)
        .bind(now)
        .execute(conn)
        .await?;
    Ok(())
}

/// A just-in-time User (no `created_by`, SPEC §2).
pub async fn insert_user(
    conn: &mut PgConnection,
    id: Uuid,
    name: &str,
    email: Option<&str>,
    role: &str,
    now: OffsetDateTime,
) -> Result<(), sqlx::Error> {
    sqlx::query("INSERT INTO users (id, name, email, role, created_at, updated_at) VALUES ($1, $2, $3, $4, $5, $5)")
        .bind(id)
        .bind(name)
        .bind(email)
        .bind(role)
        .bind(now)
        .execute(conn)
        .await?;
    Ok(())
}

/// Set a role, never the Owner's. `true` when a row changed.
pub async fn set_role_unless_owner(
    conn: &mut PgConnection,
    user_id: Uuid,
    role: &str,
    now: OffsetDateTime,
) -> Result<bool, sqlx::Error> {
    let done = sqlx::query(
        "UPDATE users SET role = $2, updated_at = $3 WHERE id = $1 AND role <> 'owner' AND role <> $2",
    )
    .bind(user_id)
    .bind(role)
    .bind(now)
    .execute(conn)
    .await?;
    Ok(done.rows_affected() == 1)
}

/// The Owner of a bootstrap by `(iss, sub)` (SPEC §7.6.1). `false` when an Owner exists already.
pub async fn insert_owner(
    conn: &mut PgConnection,
    id: Uuid,
    name: &str,
    email: Option<&str>,
    now: OffsetDateTime,
) -> Result<bool, sqlx::Error> {
    let done = sqlx::query(
        "INSERT INTO users (id, name, email, role, created_at, updated_at) VALUES ($1, $2, $3, 'owner', $4, $4) \
         ON CONFLICT ((true)) WHERE role = 'owner' DO NOTHING",
    )
    .bind(id)
    .bind(name)
    .bind(email)
    .bind(now)
    .execute(conn)
    .await?;
    Ok(done.rows_affected() == 1)
}

pub async fn identity_subject(
    conn: &mut PgConnection,
    id: Uuid,
) -> Result<Option<String>, sqlx::Error> {
    sqlx::query_scalar("SELECT subject FROM external_identities WHERE id = $1")
        .bind(id)
        .fetch_optional(conn)
        .await
}
