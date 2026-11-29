//! Outcomes (SPEC §2.3, §5.4).

use crate::{
    domain::{ids::Uuid, principal::ActorRef},
    http::{extract::Page, problem::ApiError},
    store::{
        keyset,
        page::{self, Paged},
    },
};
use serde_json::json;
use sqlx::{FromRow, PgConnection};
use time::OffsetDateTime;

#[derive(Debug, Clone, FromRow)]
pub struct OutcomeRow {
    pub id: Uuid,
    pub name: String,
    pub now: Option<String>,
    pub description: Option<String>,
    pub created_at: OffsetDateTime,
    pub updated_at: OffsetDateTime,
}

pub async fn insert(
    conn: &mut PgConnection,
    id: Uuid,
    name: &str,
    now_text: Option<&str>,
    description: Option<&str>,
    by: ActorRef,
    at: OffsetDateTime,
) -> Result<(), sqlx::Error> {
    sqlx::query(
        "INSERT INTO outcomes (id, name, now, description, created_by_kind, created_by_id, created_at, updated_at) \
         VALUES ($1, $2, $3, $4, $5, $6, $7, $7)",
    )
    .bind(id)
    .bind(name)
    .bind(now_text)
    .bind(description)
    .bind(by.kind())
    .bind(by.id())
    .bind(at)
    .execute(conn)
    .await?;
    Ok(())
}

pub async fn get(conn: &mut PgConnection, id: Uuid) -> Result<Option<OutcomeRow>, sqlx::Error> {
    sqlx::query_as(
        "SELECT id, name, now, description, created_at, updated_at FROM outcomes WHERE id = $1",
    )
    .bind(id)
    .fetch_optional(conn)
    .await
}

/// `Some(None)` clears a field; `None` leaves it.
#[derive(Debug, Default, Clone)]
pub struct Change<'a> {
    pub name: Option<&'a str>,
    pub now: Option<Option<&'a str>>,
    pub description: Option<Option<&'a str>>,
}

pub async fn update(
    conn: &mut PgConnection,
    id: Uuid,
    c: &Change<'_>,
    by: ActorRef,
    at: OffsetDateTime,
) -> Result<(), sqlx::Error> {
    sqlx::query(
        "UPDATE outcomes SET name = COALESCE($2, name), now = CASE WHEN $3 THEN $4 ELSE now END, \
                description = CASE WHEN $5 THEN $6 ELSE description END, \
                updated_by_kind = $7, updated_by_id = $8, updated_at = $9 WHERE id = $1",
    )
    .bind(id)
    .bind(c.name)
    .bind(c.now.is_some())
    .bind(c.now.flatten())
    .bind(c.description.is_some())
    .bind(c.description.flatten())
    .bind(by.kind())
    .bind(by.id())
    .bind(at)
    .execute(conn)
    .await?;
    Ok(())
}

/// Outcomes by `name, id`.
pub async fn list(conn: &mut PgConnection, page: &Page) -> Result<Paged<OutcomeRow>, ApiError> {
    let filter = page::filter_hash("name_id", &[]);
    let (after_name, after_id) = keyset::name_id(page::after(page, &filter)?)?.unzip();
    let rows: Vec<OutcomeRow> = sqlx::query_as(
        "SELECT id, name, now, description, created_at, updated_at FROM outcomes \
         WHERE ($1::text IS NULL OR (name, id) > ($1, $2)) ORDER BY name, id LIMIT $3",
    )
    .bind(after_name)
    .bind(after_id)
    .bind(page::fetch_size(page.limit))
    .fetch_all(conn)
    .await?;
    Ok(page::finish(rows, page.limit, &filter, |r| {
        vec![json!(r.name), json!(r.id.to_string())]
    }))
}
