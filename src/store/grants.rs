//! Floor grants (ADR-0024): which Service Account runs or serves which Floor.

use crate::domain::{grant::Purpose, ids::Uuid, principal::ActorRef};
use sqlx::{FromRow, PgConnection};
use time::OffsetDateTime;

#[derive(Debug, Clone, FromRow)]
pub struct GrantRow {
    pub service_account_id: Uuid,
    pub floor_id: Uuid,
    pub purpose: String,
    pub created_by_kind: String,
    pub created_by_id: Uuid,
    pub created_at: OffsetDateTime,
    pub updated_at: OffsetDateTime,
}

const COLUMNS: &str =
    "service_account_id, floor_id, purpose, created_by_kind, created_by_id, created_at, updated_at";

pub async fn get(
    conn: &mut PgConnection,
    service_account_id: Uuid,
    floor_id: Uuid,
) -> Result<Option<GrantRow>, sqlx::Error> {
    sqlx::query_as(sqlx::AssertSqlSafe(format!(
        "SELECT {COLUMNS} FROM floor_grants WHERE service_account_id = $1 AND floor_id = $2"
    )))
    .bind(service_account_id)
    .bind(floor_id)
    .fetch_optional(conn)
    .await
}

/// Grant the Floor, or change the purpose of the grant that exists; `created_by` and `created_at` stay those of the
/// first grant.
pub async fn upsert(
    conn: &mut PgConnection,
    service_account_id: Uuid,
    floor_id: Uuid,
    purpose: Purpose,
    by: ActorRef,
    now: OffsetDateTime,
) -> Result<(), sqlx::Error> {
    sqlx::query(
        "INSERT INTO floor_grants (service_account_id, floor_id, purpose, created_by_kind, created_by_id, \
                                   created_at, updated_at) \
         VALUES ($1, $2, $3, $4, $5, $6, $6) \
         ON CONFLICT (service_account_id, floor_id) DO UPDATE SET purpose = EXCLUDED.purpose, \
           updated_at = CASE WHEN floor_grants.purpose = EXCLUDED.purpose THEN floor_grants.updated_at \
                             ELSE EXCLUDED.updated_at END",
    )
    .bind(service_account_id)
    .bind(floor_id)
    .bind(purpose.as_str())
    .bind(by.kind())
    .bind(by.id())
    .bind(now)
    .execute(conn)
    .await?;
    Ok(())
}

pub async fn delete(
    conn: &mut PgConnection,
    service_account_id: Uuid,
    floor_id: Uuid,
) -> Result<(), sqlx::Error> {
    sqlx::query("DELETE FROM floor_grants WHERE service_account_id = $1 AND floor_id = $2")
        .bind(service_account_id)
        .bind(floor_id)
        .execute(conn)
        .await?;
    Ok(())
}

/// Whether the account is granted `floor_id` for `purpose`.
pub async fn holds(
    conn: &mut PgConnection,
    service_account_id: Uuid,
    floor_id: Uuid,
    purpose: Purpose,
) -> Result<bool, sqlx::Error> {
    sqlx::query_scalar(
        "SELECT EXISTS (SELECT 1 FROM floor_grants \
         WHERE service_account_id = $1 AND floor_id = $2 AND purpose = $3)",
    )
    .bind(service_account_id)
    .bind(floor_id)
    .bind(purpose.as_str())
    .fetch_one(conn)
    .await
}

/// The purposes the account is granted some Floor for, sorted.
pub async fn purposes_of(
    conn: &mut PgConnection,
    service_account_id: Uuid,
) -> Result<Vec<Purpose>, sqlx::Error> {
    let names: Vec<String> = sqlx::query_scalar(
        "SELECT DISTINCT purpose FROM floor_grants WHERE service_account_id = $1",
    )
    .bind(service_account_id)
    .fetch_all(conn)
    .await?;
    let mut purposes: Vec<Purpose> = names.iter().filter_map(|n| Purpose::parse(n)).collect();
    purposes.sort();
    Ok(purposes)
}
