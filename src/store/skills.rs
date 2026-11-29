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
pub struct SkillRow {
    pub id: Uuid,
    pub floor_revision_id: Uuid,
    pub floor_id: Uuid,
    pub name: String,
    pub archive_sha256: String,
    pub archive_size: i64,
    pub archive_media_type: String,
    pub created_at: OffsetDateTime,
    pub updated_at: OffsetDateTime,
}

const SELECT: &str = "SELECT k.id, k.floor_revision_id, k.floor_id, k.name, k.archive_sha256, \
    f.size AS archive_size, f.media_type AS archive_media_type, k.created_at, k.updated_at \
    FROM skills k JOIN files f ON f.floor_id = k.floor_id AND f.sha256 = k.archive_sha256 ";

pub struct NewSkill<'a> {
    pub id: Uuid,
    pub revision_id: Uuid,
    pub floor_id: Uuid,
    pub name: &'a str,
    pub archive_sha256: &'a str,
}

pub async fn insert(
    conn: &mut PgConnection,
    k: &NewSkill<'_>,
    by: ActorRef,
    at: OffsetDateTime,
) -> Result<(), sqlx::Error> {
    sqlx::query(
        "INSERT INTO skills (id, floor_revision_id, floor_id, name, archive_sha256, created_by_kind, created_by_id, \
         created_at, updated_at) VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $8)",
    )
    .bind(k.id)
    .bind(k.revision_id)
    .bind(k.floor_id)
    .bind(k.name)
    .bind(k.archive_sha256)
    .bind(by.kind())
    .bind(by.id())
    .bind(at)
    .execute(conn)
    .await?;
    Ok(())
}

pub async fn set_archive(
    conn: &mut PgConnection,
    id: Uuid,
    archive_sha256: &str,
    by: ActorRef,
    at: OffsetDateTime,
) -> Result<(), sqlx::Error> {
    sqlx::query(
        "UPDATE skills SET archive_sha256 = $2, updated_by_kind = $3, updated_by_id = $4, updated_at = $5 \
         WHERE id = $1",
    )
    .bind(id)
    .bind(archive_sha256)
    .bind(by.kind())
    .bind(by.id())
    .bind(at)
    .execute(conn)
    .await?;
    Ok(())
}

pub async fn get(conn: &mut PgConnection, id: Uuid) -> Result<Option<SkillRow>, sqlx::Error> {
    sqlx::query_as(sqlx::AssertSqlSafe(format!("{SELECT}WHERE k.id = $1")))
        .bind(id)
        .fetch_optional(conn)
        .await
}

pub async fn delete(conn: &mut PgConnection, id: Uuid) -> Result<(), sqlx::Error> {
    sqlx::query("DELETE FROM skills WHERE id = $1")
        .bind(id)
        .execute(conn)
        .await?;
    Ok(())
}

pub async fn names(conn: &mut PgConnection, revision_id: Uuid) -> Result<Vec<String>, sqlx::Error> {
    sqlx::query_scalar("SELECT name FROM skills WHERE floor_revision_id = $1")
        .bind(revision_id)
        .fetch_all(conn)
        .await
}

pub async fn stations_using(
    conn: &mut PgConnection,
    revision_id: Uuid,
    name: &str,
) -> Result<Vec<String>, sqlx::Error> {
    sqlx::query_scalar(
        "SELECT name FROM stations WHERE floor_revision_id = $1 AND $2 = ANY(skills) ORDER BY name",
    )
    .bind(revision_id)
    .bind(name)
    .fetch_all(conn)
    .await
}

#[derive(Debug, Default, Clone)]
pub struct SkillFilter {
    pub floor_revision_id: Option<Uuid>,
    pub name: Option<String>,
    pub only_station: Option<Uuid>,
}

pub async fn list(
    conn: &mut PgConnection,
    f: &SkillFilter,
    page: &Page,
) -> Result<Paged<SkillRow>, ApiError> {
    let (rev, station) = (
        f.floor_revision_id.map(|v| v.to_string()),
        f.only_station.map(|v| v.to_string()),
    );
    let mut filters: Vec<(&str, &str)> = Vec::new();
    for (k, v) in [
        ("floor_revision_id", rev.as_deref()),
        ("name", f.name.as_deref()),
        ("only_station", station.as_deref()),
    ] {
        if let Some(v) = v {
            filters.push((k, v));
        }
    }
    let filter = page::filter_hash("revision_name_id", &filters);
    let after = keyset::owner_name_id(page::after(page, &filter)?)?;
    let (a_rev, a_name, a_id) = match after {
        Some((r, n, i)) => (Some(r), Some(n), Some(i)),
        None => (None, None, None),
    };
    let rows: Vec<SkillRow> = sqlx::query_as(sqlx::AssertSqlSafe(format!(
        "{SELECT}WHERE ($1::uuid IS NULL OR k.floor_revision_id = $1) AND ($2::text IS NULL OR k.name = $2) \
           AND ($3::uuid IS NULL OR EXISTS (SELECT 1 FROM stations s WHERE s.id = $3 \
                AND s.floor_revision_id = k.floor_revision_id AND k.name = ANY(s.skills))) \
           AND ($4::uuid IS NULL OR (k.floor_revision_id, k.name COLLATE \"C\", k.id) > ($4, $5 COLLATE \"C\", $6)) \
         ORDER BY k.floor_revision_id, k.name COLLATE \"C\", k.id LIMIT $7"
    )))
    .bind(f.floor_revision_id)
    .bind(f.name.as_deref())
    .bind(f.only_station)
    .bind(a_rev)
    .bind(a_name)
    .bind(a_id)
    .bind(page::fetch_size(page.limit))
    .fetch_all(conn)
    .await?;
    Ok(page::finish(rows, page.limit, &filter, |r| {
        vec![
            json!(r.floor_revision_id.to_string()),
            json!(r.name),
            json!(r.id.to_string()),
        ]
    }))
}

pub async fn used_by_station(
    conn: &mut PgConnection,
    skill_id: Uuid,
    station_id: Uuid,
) -> Result<bool, sqlx::Error> {
    sqlx::query_scalar(
        "SELECT EXISTS (SELECT 1 FROM skills k JOIN stations s ON s.floor_revision_id = k.floor_revision_id \
            AND k.name = ANY(s.skills) WHERE k.id = $1 AND s.id = $2)",
    )
    .bind(skill_id)
    .bind(station_id)
    .fetch_one(conn)
    .await
}

pub async fn copy(
    conn: &mut PgConnection,
    from_revision: Uuid,
    to_revision: Uuid,
    by: ActorRef,
    at: OffsetDateTime,
    mut new_id: impl FnMut() -> Uuid,
) -> Result<(), sqlx::Error> {
    let old: Vec<(Uuid, String, String)> = sqlx::query_as(
        "SELECT floor_id, name, archive_sha256 FROM skills WHERE floor_revision_id = $1",
    )
    .bind(from_revision)
    .fetch_all(&mut *conn)
    .await?;
    for (floor_id, name, archive_sha256) in old {
        let k = NewSkill {
            id: new_id(),
            revision_id: to_revision,
            floor_id,
            name: &name,
            archive_sha256: &archive_sha256,
        };
        insert(conn, &k, by, at).await?;
    }
    Ok(())
}
