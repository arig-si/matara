use crate::{
    domain::{
        ids::Uuid,
        principal::{Actor, ActorRef, Principal},
    },
    store::visibility,
};
use sqlx::{AssertSqlSafe, FromRow, PgConnection};
use time::OffsetDateTime;

#[derive(Debug, Clone, PartialEq, Eq, FromRow)]
pub struct FileRow {
    pub floor_id: Uuid,
    pub sha256: String,
    pub size: i64,
    pub media_type: String,
    pub created_at: OffsetDateTime,
}

pub async fn get(
    conn: &mut PgConnection,
    floor_id: Uuid,
    sha256: &str,
) -> Result<Option<FileRow>, sqlx::Error> {
    sqlx::query_as(
        "SELECT floor_id, sha256, size, media_type, created_at FROM files WHERE floor_id = $1 AND sha256 = $2",
    )
    .bind(floor_id)
    .bind(sha256)
    .fetch_optional(conn)
    .await
}

pub async fn existing(
    conn: &mut PgConnection,
    floor_id: Uuid,
    sha256s: &[String],
) -> Result<Vec<FileRow>, sqlx::Error> {
    if sha256s.is_empty() {
        return Ok(Vec::new());
    }
    sqlx::query_as(
        "SELECT floor_id, sha256, size, media_type, created_at FROM files \
         WHERE floor_id = $1 AND sha256 = ANY($2)",
    )
    .bind(floor_id)
    .bind(sha256s.to_vec())
    .fetch_all(conn)
    .await
}

pub async fn skill_check(
    conn: &mut PgConnection,
    floor_id: Uuid,
    sha256: &str,
) -> Result<Option<(Option<String>, Option<String>, Option<String>)>, sqlx::Error> {
    sqlx::query_as(
        "SELECT skill_check, skill_refusal_code, skill_refusal FROM files WHERE floor_id = $1 AND sha256 = $2",
    )
    .bind(floor_id)
    .bind(sha256)
    .fetch_optional(conn)
    .await
}

pub async fn set_skill_check(
    conn: &mut PgConnection,
    floor_id: Uuid,
    sha256: &str,
    refusal: Option<(&str, &str)>,
) -> Result<(), sqlx::Error> {
    sqlx::query(
        "UPDATE files SET skill_check = $3, skill_refusal_code = $4, skill_refusal = $5 \
         WHERE floor_id = $1 AND sha256 = $2 AND skill_check IS NULL",
    )
    .bind(floor_id)
    .bind(sha256)
    .bind(if refusal.is_some() {
        "refused"
    } else {
        "passed"
    })
    .bind(refusal.map(|r| r.0))
    .bind(refusal.map(|r| r.1))
    .execute(conn)
    .await?;
    Ok(())
}

pub async fn insert(
    conn: &mut PgConnection,
    floor_id: Uuid,
    sha256: &str,
    size: i64,
    media_type: &str,
    by: ActorRef,
    at: OffsetDateTime,
) -> Result<bool, sqlx::Error> {
    let done = sqlx::query(
        "INSERT INTO files (floor_id, sha256, size, media_type, created_by_kind, created_by_id, created_at) \
         VALUES ($1, $2, $3, $4, $5, $6, $7) ON CONFLICT DO NOTHING",
    )
    .bind(floor_id)
    .bind(sha256)
    .bind(size)
    .bind(media_type)
    .bind(by.kind())
    .bind(by.id())
    .bind(at)
    .execute(conn)
    .await?;
    Ok(done.rows_affected() == 1)
}

pub async fn referenced_for(
    conn: &mut PgConnection,
    p: &Principal,
    floor_id: Uuid,
    sha256: &str,
) -> Result<bool, sqlx::Error> {
    let vis = visibility::work_item_filter(p, "w", 3);
    let station = match &p.actor {
        Actor::StationWorker { station_id, .. } => Some(*station_id),
        _ => None,
    };
    let n = 3 + vis.values.len();
    let sql = format!(
        "SELECT EXISTS (SELECT 1 FROM attachments a JOIN work_items w ON w.id = a.work_item_id \
                         WHERE a.file_floor_id = $1 AND a.file_sha256 = $2 AND {}) \
             OR EXISTS (SELECT 1 FROM skills k \
                         JOIN stations s ON s.floor_revision_id = k.floor_revision_id AND k.name = ANY(s.skills) \
                         WHERE s.id = ${n} AND k.floor_id = $1 AND k.archive_sha256 = $2)",
        vis.sql
    );
    let mut q = sqlx::query_scalar(AssertSqlSafe(sql))
        .bind(floor_id)
        .bind(sha256);
    for v in vis.values {
        q = q.bind(v);
    }
    q.bind(station).fetch_one(conn).await
}
