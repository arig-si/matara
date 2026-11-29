//! API Tokens (SPEC §2.1, ADR-0009). Only the HMAC of a secret is stored; every function takes the caller's
//! connection so `app` owns the transaction.

use super::page::{self, Paged};
use crate::{
    domain::{
        ids::Uuid,
        principal::{ActorRef, Scope},
    },
    http::{extract::Page, problem::ApiError},
};
use serde_json::{Value, json};
use sqlx::{FromRow, PgConnection};
use time::OffsetDateTime;

/// The holder of a token: exactly one of a User and a Service Account.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Holder {
    User(Uuid),
    ServiceAccount(Uuid),
}

impl Holder {
    pub fn kind(self) -> &'static str {
        match self {
            Holder::User(_) => "user",
            Holder::ServiceAccount(_) => "service_account",
        }
    }
    pub fn id(self) -> Uuid {
        match self {
            Holder::User(id) | Holder::ServiceAccount(id) => id,
        }
    }
}

pub struct NewTokenRow<'a> {
    pub id: Uuid,
    pub holder: Holder,
    pub name: &'a str,
    /// Stored sorted and unique.
    pub scopes: &'a [Scope],
    pub prefix: &'a str,
    pub secret_hash: &'a [u8],
    pub expires_at: Option<OffsetDateTime>,
    pub created_by: ActorRef,
    pub now: OffsetDateTime,
}

pub async fn insert(conn: &mut PgConnection, t: &NewTokenRow<'_>) -> Result<(), sqlx::Error> {
    let mut scopes: Vec<Scope> = t.scopes.to_vec();
    scopes.sort();
    scopes.dedup();
    let scopes: Vec<&str> = scopes.into_iter().map(Scope::as_str).collect();
    let (user_id, sa_id) = match t.holder {
        Holder::User(id) => (Some(id), None),
        Holder::ServiceAccount(id) => (None, Some(id)),
    };
    sqlx::query(
        "INSERT INTO api_tokens (id, user_id, service_account_id, name, scopes, prefix, secret_hash, expires_at, \
                                 created_by_kind, created_by_id, created_at, updated_at) \
         VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $11)",
    )
    .bind(t.id)
    .bind(user_id)
    .bind(sa_id)
    .bind(t.name)
    .bind(&scopes)
    .bind(t.prefix)
    .bind(t.secret_hash)
    .bind(t.expires_at)
    .bind(t.created_by.kind())
    .bind(t.created_by.id())
    .bind(t.now)
    .execute(conn)
    .await?;
    Ok(())
}

/// Everything authentication needs about a token and its holder, in one query.
#[derive(Debug, Clone, FromRow)]
pub struct AuthRow {
    pub id: Uuid,
    pub secret_hash: Vec<u8>,
    pub scopes: Vec<String>,
    pub expires_at: Option<OffsetDateTime>,
    pub revoked_at: Option<OffsetDateTime>,
    pub last_used_at: Option<OffsetDateTime>,
    pub user_id: Option<Uuid>,
    pub user_role: Option<String>,
    pub user_status: Option<String>,
    pub sa_id: Option<Uuid>,
    pub sa_role: Option<String>,
    pub sa_status: Option<String>,
    pub station_id: Option<Uuid>,
    pub floor_revision_id: Option<Uuid>,
}

pub async fn find_for_auth(
    conn: &mut PgConnection,
    prefix: &str,
) -> Result<Option<AuthRow>, sqlx::Error> {
    sqlx::query_as(
        "SELECT t.id, t.secret_hash, t.scopes, t.expires_at, t.revoked_at, t.last_used_at, \
                u.id AS user_id, u.role AS user_role, u.status AS user_status, \
                sa.id AS sa_id, sa.role AS sa_role, sa.status AS sa_status, \
                sa.station_id, st.floor_revision_id \
         FROM api_tokens t \
         LEFT JOIN users u ON u.id = t.user_id \
         LEFT JOIN service_accounts sa ON sa.id = t.service_account_id \
         LEFT JOIN stations st ON st.id = sa.station_id \
         WHERE t.prefix = $1",
    )
    .bind(prefix)
    .fetch_optional(conn)
    .await
}

/// `last_used_at` moves at most once a minute per token (ADR-0009): the statement itself is the throttle, so
/// concurrent requests cannot write it twice.
pub async fn touch_last_used(
    conn: &mut PgConnection,
    id: Uuid,
    now: OffsetDateTime,
) -> Result<(), sqlx::Error> {
    sqlx::query(
        "UPDATE api_tokens SET last_used_at = $2 \
         WHERE id = $1 AND (last_used_at IS NULL OR last_used_at <= $2 - interval '1 minute')",
    )
    .bind(id)
    .bind(now)
    .execute(conn)
    .await?;
    Ok(())
}

#[derive(Debug, Clone, FromRow)]
pub struct TokenRow {
    pub id: Uuid,
    pub user_id: Option<Uuid>,
    pub service_account_id: Option<Uuid>,
    pub name: String,
    pub scopes: Vec<String>,
    pub prefix: String,
    pub expires_at: Option<OffsetDateTime>,
    pub revoked_at: Option<OffsetDateTime>,
    pub revoked_by_kind: Option<String>,
    pub revoked_by_id: Option<Uuid>,
    pub last_used_at: Option<OffsetDateTime>,
    pub created_by_kind: String,
    pub created_by_id: Uuid,
    pub created_at: OffsetDateTime,
    pub updated_at: OffsetDateTime,
}

impl TokenRow {
    pub fn holder(&self) -> Option<Holder> {
        match (self.user_id, self.service_account_id) {
            (Some(id), None) => Some(Holder::User(id)),
            (None, Some(id)) => Some(Holder::ServiceAccount(id)),
            _ => None,
        }
    }
    pub fn revoked_by(&self) -> Option<ActorRef> {
        ActorRef::from_parts(self.revoked_by_kind.as_deref()?, self.revoked_by_id?)
    }
    pub fn created_by(&self) -> Option<ActorRef> {
        ActorRef::from_parts(&self.created_by_kind, self.created_by_id)
    }
    pub fn scopes(&self) -> Vec<Scope> {
        self.scopes.iter().filter_map(|s| Scope::parse(s)).collect()
    }
}

macro_rules! select_tokens {
    ($tail:literal) => {
        concat!(
            "SELECT id, user_id, service_account_id, name, scopes, prefix, expires_at, revoked_at, \
             revoked_by_kind, revoked_by_id, last_used_at, created_by_kind, created_by_id, created_at, updated_at \
             FROM api_tokens ",
            $tail
        )
    };
}

pub async fn get(conn: &mut PgConnection, id: Uuid) -> Result<Option<TokenRow>, sqlx::Error> {
    sqlx::query_as(select_tokens!("WHERE id = $1"))
        .bind(id)
        .fetch_optional(conn)
        .await
}

/// The ids of a User's usable tokens (not revoked, not expired) named `name`, oldest first.
pub async fn usable_of_user_named(
    conn: &mut PgConnection,
    user_id: Uuid,
    name: &str,
    now: OffsetDateTime,
) -> Result<Vec<Uuid>, sqlx::Error> {
    sqlx::query_scalar(
        "SELECT id FROM api_tokens \
         WHERE user_id = $1 AND name = $2 AND revoked_at IS NULL AND (expires_at IS NULL OR expires_at > $3) \
         ORDER BY created_at, id",
    )
    .bind(user_id)
    .bind(name)
    .bind(now)
    .fetch_all(conn)
    .await
}

/// A holder's tokens, newest first (`created_at DESC, id DESC`), a page at a time.
pub async fn list(
    conn: &mut PgConnection,
    holder: Holder,
    page: &Page,
) -> Result<Paged<TokenRow>, ApiError> {
    const ORDER: &str = "created_at_desc_id_desc";
    let filter = page::filter_hash(ORDER, &[("holder", &holder.id().to_string())]);
    let after = page::after(page, &filter)?;
    let (created_at, id) = match after.as_deref() {
        Some([Value::Number(micros), Value::String(id)]) => {
            let micros = micros.as_i64().ok_or_else(ApiError::invalid_cursor)?;
            let at = OffsetDateTime::from_unix_timestamp_nanos(i128::from(micros) * 1000)
                .map_err(|_| ApiError::invalid_cursor())?;
            let id = crate::domain::ids::parse_id(id).ok_or_else(ApiError::invalid_cursor)?;
            (Some(at), Some(id))
        }
        None => (None, None),
        Some(_) => return Err(ApiError::invalid_cursor()),
    };
    // two literal statements, so each uses its own (holder, created_at, id) index
    let query = match holder {
        Holder::User(_) => sqlx::query_as(select_tokens!(
            "WHERE user_id = $1 AND ($2::timestamptz IS NULL OR (created_at, id) < ($2, $3)) \
             ORDER BY created_at DESC, id DESC LIMIT $4"
        )),
        Holder::ServiceAccount(_) => sqlx::query_as(select_tokens!(
            "WHERE service_account_id = $1 AND ($2::timestamptz IS NULL OR (created_at, id) < ($2, $3)) \
             ORDER BY created_at DESC, id DESC LIMIT $4"
        )),
    };
    let rows: Vec<TokenRow> = query
        .bind(holder.id())
        .bind(created_at)
        .bind(id)
        .bind(page::fetch_size(page.limit))
        .fetch_all(conn)
        .await?;
    Ok(page::finish(rows, page.limit, &filter, |r| {
        let micros = i64::try_from(r.created_at.unix_timestamp_nanos() / 1000).unwrap_or(i64::MAX);
        vec![json!(micros), json!(r.id.to_string())]
    }))
}

/// Revoke a token and tell every instance (`pg_notify`, delivered at commit). Revoking a revoked token changes
/// nothing: `false`, and no notification.
pub async fn revoke(
    conn: &mut PgConnection,
    id: Uuid,
    by: ActorRef,
    now: OffsetDateTime,
) -> Result<bool, sqlx::Error> {
    let done = sqlx::query(
        "UPDATE api_tokens SET revoked_at = $2, revoked_by_kind = $3, revoked_by_id = $4, updated_at = $2 \
         WHERE id = $1 AND revoked_at IS NULL",
    )
    .bind(id)
    .bind(now)
    .bind(by.kind())
    .bind(by.id())
    .execute(&mut *conn)
    .await?;
    if done.rows_affected() == 0 {
        return Ok(false);
    }
    notify_revoked(conn, id).await?;
    Ok(true)
}

pub const REVOKED_CHANNEL: &str = "matara_auth_revoked";

/// `pg_notify('matara_auth_revoked', 'token:<id>')` (SPEC §5.2); a listener closes streams of that token (S7, S8).
pub async fn notify_revoked(conn: &mut PgConnection, token_id: Uuid) -> Result<(), sqlx::Error> {
    sqlx::query("SELECT pg_notify($1, $2)")
        .bind(REVOKED_CHANNEL)
        .bind(format!("token:{token_id}"))
        .execute(conn)
        .await?;
    Ok(())
}

/// Whether the token is still usable: not revoked, not expired, its holder active (stream re-check, ADR-0011).
pub async fn alive(
    conn: &mut PgConnection,
    id: Uuid,
    now: OffsetDateTime,
) -> Result<bool, sqlx::Error> {
    sqlx::query_scalar(
        "SELECT EXISTS (SELECT 1 FROM api_tokens t \
         LEFT JOIN users u ON u.id = t.user_id \
         LEFT JOIN service_accounts sa ON sa.id = t.service_account_id \
         WHERE t.id = $1 AND t.revoked_at IS NULL AND (t.expires_at IS NULL OR t.expires_at > $2) \
           AND COALESCE(u.status, sa.status) = 'active')",
    )
    .bind(id)
    .bind(now)
    .fetch_one(conn)
    .await
}
