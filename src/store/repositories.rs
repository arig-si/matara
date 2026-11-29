use crate::{
    domain::ids::Uuid,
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
pub struct RepositoryRow {
    pub id: Uuid,
    pub work_order_id: Uuid,
    pub name: String,
    pub deliverable: bool,
    pub created_at: OffsetDateTime,
}

pub struct NewRepository<'a> {
    pub id: Uuid,
    pub work_order_id: Uuid,
    pub name: &'a str,
    pub deliverable: bool,
    pub at: OffsetDateTime,
}

pub async fn insert(conn: &mut PgConnection, n: &NewRepository<'_>) -> Result<(), sqlx::Error> {
    sqlx::query(
        "INSERT INTO repositories (id, work_order_id, name, deliverable, created_at) VALUES ($1, $2, $3, $4, $5)",
    )
    .bind(n.id)
    .bind(n.work_order_id)
    .bind(n.name)
    .bind(n.deliverable)
    .bind(n.at)
    .execute(conn)
    .await?;
    Ok(())
}

pub async fn get(conn: &mut PgConnection, id: Uuid) -> Result<Option<RepositoryRow>, sqlx::Error> {
    sqlx::query_as(
        "SELECT id, work_order_id, name, deliverable, created_at FROM repositories WHERE id = $1",
    )
    .bind(id)
    .fetch_optional(conn)
    .await
}

pub async fn named(
    conn: &mut PgConnection,
    work_order_id: Uuid,
    name: &str,
) -> Result<Option<RepositoryRow>, sqlx::Error> {
    sqlx::query_as(
        "SELECT id, work_order_id, name, deliverable, created_at FROM repositories \
         WHERE work_order_id = $1 AND name = $2",
    )
    .bind(work_order_id)
    .bind(name)
    .fetch_optional(conn)
    .await
}

pub async fn list_for_work_order(
    conn: &mut PgConnection,
    work_order_id: Uuid,
    deliverable: Option<bool>,
    page: &Page,
) -> Result<Paged<RepositoryRow>, ApiError> {
    let wo = work_order_id.to_string();
    let d = deliverable.map(|d| d.to_string());
    let mut pairs: Vec<(&str, &str)> = vec![("work_order_id", wo.as_str())];
    if let Some(d) = &d {
        pairs.push(("deliverable", d));
    }
    let filter = page::filter_hash("name_id", &pairs);
    let (after_name, after_id) = keyset::name_id(page::after(page, &filter)?)?.unzip();
    let rows: Vec<RepositoryRow> = sqlx::query_as(
        "SELECT id, work_order_id, name, deliverable, created_at FROM repositories \
         WHERE work_order_id = $1 AND ($2::boolean IS NULL OR deliverable = $2) \
           AND ($3::text IS NULL OR (name COLLATE \"C\", id) > ($3::text COLLATE \"C\", $4)) \
         ORDER BY name COLLATE \"C\", id LIMIT $5",
    )
    .bind(work_order_id)
    .bind(deliverable)
    .bind(after_name)
    .bind(after_id)
    .bind(page::fetch_size(page.limit))
    .fetch_all(conn)
    .await?;
    Ok(page::finish(rows, page.limit, &filter, |r| {
        vec![json!(r.name), json!(r.id.to_string())]
    }))
}
