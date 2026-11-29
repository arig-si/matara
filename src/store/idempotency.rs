//! Idempotency keys (ADR-0006). The key row lives in the action's own transaction: the first statement is
//! `INSERT … ON CONFLICT DO NOTHING`, so a concurrent duplicate blocks on the unique index until the first
//! transaction commits or rolls back.

use crate::{
    crypto::{Keys, constant_time_eq},
    http::problem::ApiError,
};
use serde_json::Value;
use sqlx::{PgConnection, PgPool, Row};
use time::OffsetDateTime;

/// A response as stored: status and JSON body (`None` for no body).
#[derive(Debug, Clone, PartialEq)]
pub struct StoredResponse {
    pub status: u16,
    pub body: Option<Value>,
}

#[derive(Debug, Clone, PartialEq)]
pub enum Claim {
    /// This transaction owns the key; run the action.
    Fresh,
    /// Same Actor, key and fingerprint: return the first result.
    Replay(StoredResponse),
    /// Same Actor and key, different fingerprint.
    Reused,
}

/// Status written while the first transaction runs; never visible outside it.
const PENDING: i16 = 0;

/// The row a stored body is bound to: a body cannot be moved to another (Actor, key).
fn aad(actor_key: &str, key: &str) -> Vec<u8> {
    let mut a = actor_key.as_bytes().to_vec();
    a.push(0);
    a.extend_from_slice(key.as_bytes());
    a
}

pub async fn claim(
    conn: &mut PgConnection,
    keys: &Keys,
    actor_key: &str,
    key: &str,
    fingerprint: &[u8],
    now: OffsetDateTime,
    expires_at: OffsetDateTime,
) -> Result<Claim, ApiError> {
    // An expired key that the purge has not reached yet counts as absent.
    sqlx::query(
        "DELETE FROM idempotency_keys WHERE actor_key = $1 AND key = $2 AND expires_at <= $3",
    )
    .bind(actor_key)
    .bind(key)
    .bind(now)
    .execute(&mut *conn)
    .await?;
    let inserted = sqlx::query(
        "INSERT INTO idempotency_keys (actor_key, key, fingerprint, response_status, response_body, created_at, expires_at)
         VALUES ($1, $2, $3, $4, NULL, $5, $6)
         ON CONFLICT (actor_key, key) DO NOTHING
         RETURNING 1",
    )
    .bind(actor_key)
    .bind(key)
    .bind(fingerprint)
    .bind(PENDING)
    .bind(now)
    .bind(expires_at)
    .fetch_optional(&mut *conn)
    .await?;
    if inserted.is_some() {
        return Ok(Claim::Fresh);
    }
    let row = sqlx::query(
        "SELECT fingerprint, response_status, response_body FROM idempotency_keys
         WHERE actor_key = $1 AND key = $2",
    )
    .bind(actor_key)
    .bind(key)
    .fetch_one(&mut *conn)
    .await?;
    let stored: Vec<u8> = row.try_get("fingerprint")?;
    if !constant_time_eq(&stored, fingerprint) {
        return Ok(Claim::Reused);
    }
    let status: i16 = row.try_get("response_status")?;
    let sealed: Option<Vec<u8>> = row.try_get("response_body")?;
    // a body that cannot be opened (the secret key changed within the TTL) is never answered by running the
    // action again
    let body = sealed
        .map(|b| {
            keys.open_idempotent(&b, &aad(actor_key, key))
                .and_then(|p| serde_json::from_slice(&p).ok())
                .ok_or_else(|| {
                    tracing::error!("a stored idempotent response cannot be opened");
                    ApiError::internal()
                })
        })
        .transpose()?;
    Ok(Claim::Replay(StoredResponse {
        status: u16::try_from(status).unwrap_or(500),
        body,
    }))
}

/// Record the outcome of the action on the claimed row (same transaction).
pub async fn complete(
    conn: &mut PgConnection,
    keys: &Keys,
    actor_key: &str,
    key: &str,
    response: &StoredResponse,
) -> Result<(), sqlx::Error> {
    let sealed = response
        .body
        .as_ref()
        .map(|b| {
            serde_json::to_vec(b)
                .map(|p| keys.seal_idempotent(&p, &aad(actor_key, key)))
                .map_err(|_| sqlx::Error::Protocol("response body is not JSON".into()))
        })
        .transpose()?;
    sqlx::query("UPDATE idempotency_keys SET response_status = $3, response_body = $4 WHERE actor_key = $1 AND key = $2")
        .bind(actor_key)
        .bind(key)
        .bind(i16::try_from(response.status).unwrap_or(500))
        .bind(sealed)
        .execute(conn)
        .await?;
    Ok(())
}

/// Delete expired keys; returns how many.
pub async fn purge_expired(pool: &PgPool, now: OffsetDateTime) -> Result<u64, sqlx::Error> {
    let r = sqlx::query("DELETE FROM idempotency_keys WHERE expires_at < $1")
        .bind(now)
        .execute(pool)
        .await?;
    Ok(r.rows_affected())
}
