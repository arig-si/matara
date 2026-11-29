//! API Token authentication (ADR-0009, domain §7.7): token → `Principal`, or 401.

use crate::{
    crypto::{self, Keys},
    domain::principal::{Actor, Credential, Principal, Role, Scope},
    http::problem::ApiError,
    store::tokens::{self, AuthRow},
};
use sqlx::PgPool;
use time::{Duration, OffsetDateTime};

/// `last_used_at` is written at most this often per token.
pub const LAST_USED_THROTTLE: Duration = Duration::minutes(1);

/// The Principal of a presented API Token. Unknown, malformed, revoked and expired tokens and tokens of deactivated
/// holders are all `401` with the same Problem, so a caller learns nothing about which it was.
pub async fn authenticate_token(
    pool: &PgPool,
    keys: &Keys,
    token: &str,
    now: OffsetDateTime,
) -> Result<Principal, ApiError> {
    let Some(prefix) = crypto::parse_token(token) else {
        return Err(ApiError::unauthorized());
    };
    let mut conn = pool.acquire().await?;
    let row = tokens::find_for_auth(&mut conn, prefix).await?;
    let Some(row) = row else {
        // the same work as for a known prefix, so the two cases cost the same
        keys.verify_token(token, &[0u8; 32]);
        return Err(ApiError::unauthorized());
    };
    if !keys.verify_token(token, &row.secret_hash) {
        return Err(ApiError::unauthorized());
    }
    let principal = principal_of(&row, now).ok_or_else(ApiError::unauthorized)?;
    if row
        .last_used_at
        .is_none_or(|t| now - t >= LAST_USED_THROTTLE)
        && let Err(e) = tokens::touch_last_used(&mut conn, row.id, now).await
    {
        // not worth failing the request for
        tracing::warn!(error = %e, token_id = %row.id, "last_used_at not updated");
    }
    Ok(principal)
}

/// `None` when the token is revoked or expired, or its holder is deactivated or inconsistent.
fn principal_of(row: &AuthRow, now: OffsetDateTime) -> Option<Principal> {
    if row.revoked_at.is_some() || row.expires_at.is_some_and(|t| t <= now) {
        return None;
    }
    let actor = match (row.user_id, row.sa_id) {
        (Some(id), None) => {
            if row.user_status.as_deref() != Some("active") {
                return None;
            }
            Actor::User {
                id,
                role: Role::parse(row.user_role.as_deref()?)?,
            }
        }
        (None, Some(id)) => {
            if row.sa_status.as_deref() != Some("active") {
                return None;
            }
            match (row.station_id, row.floor_revision_id) {
                (Some(station_id), Some(floor_revision_id)) => Actor::StationWorker {
                    service_account_id: id,
                    station_id,
                    floor_revision_id,
                },
                (None, _) => match Role::parse(row.sa_role.as_deref()?)? {
                    Role::Owner => return None,
                    role => Actor::ServiceAccount { id, role },
                },
                _ => return None,
            }
        }
        _ => return None,
    };
    let mut scopes: Vec<Scope> = row.scopes.iter().filter_map(|s| Scope::parse(s)).collect();
    scopes.sort();
    scopes.dedup();
    Some(Principal {
        actor,
        credential: Credential::Token { id: row.id, scopes },
    })
}

/// Whether a Session credential still stands: not revoked, before its absolute expiry, its User active. A Session
/// whose access cookie has expired but whose row is valid still counts (ADR-0011: a socket cannot refresh).
pub async fn session_alive(
    conn: &mut sqlx::PgConnection,
    credential: &Credential,
    now: OffsetDateTime,
) -> Result<bool, ApiError> {
    let Credential::Session { id } = credential else {
        return Ok(false);
    };
    Ok(sqlx::query_scalar(
        "SELECT EXISTS (SELECT 1 FROM sessions s JOIN users u ON u.id = s.user_id \
         WHERE s.id = $1 AND s.revoked_at IS NULL AND s.absolute_expires_at > $2 AND u.status = 'active')",
    )
    .bind(id)
    .bind(now)
    .fetch_one(conn)
    .await?)
}
