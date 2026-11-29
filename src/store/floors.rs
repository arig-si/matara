//! Floors, Floor Revisions, Station Groups and Stations (SPEC §2.2, §5.3). Writers expect the caller to hold the
//! locks of ADR-0003 (`app::tx::Locks`); nothing here locks except `lock_*` helpers named so.

use crate::{
    domain::{
        floor::{Group, Station, Tree},
        ids::Uuid,
        principal::ActorRef,
        station::{Profile, StationConfig},
    },
    http::{extract::Page, problem::ApiError},
    store::{
        keyset,
        page::{self, Paged},
    },
};
use serde_json::{Value, json};
use sqlx::{FromRow, PgConnection, types::Json};
use time::OffsetDateTime;

// ---------------------------------------------------------------- Floors

#[derive(Debug, Clone, FromRow)]
pub struct FloorRow {
    pub id: Uuid,
    pub name: String,
    pub default_revision_id: Uuid,
    pub created_at: OffsetDateTime,
    pub updated_at: OffsetDateTime,
    /// The link to the Floor's floor-services (ADR-0026): when Matara last heard its heartbeat, since when it is
    /// heard without a gap, and since when Matara has found it silent (`None` while it is heard).
    pub floor_services_heard_at: Option<OffsetDateTime>,
    pub floor_services_up_since: Option<OffsetDateTime>,
    pub floor_services_down_since: Option<OffsetDateTime>,
}

const FLOOR_COLUMNS: &str = "id, name, default_revision_id, created_at, updated_at, \
    (SELECT l.heard_at FROM floor_links l WHERE l.floor_id = floors.id) AS floor_services_heard_at, \
    (SELECT l.up_since FROM floor_links l WHERE l.floor_id = floors.id) AS floor_services_up_since, \
    (SELECT l.down_since FROM floor_links l WHERE l.floor_id = floors.id) AS floor_services_down_since";

pub async fn insert_floor(
    conn: &mut PgConnection,
    id: Uuid,
    name: &str,
    default_revision_id: Uuid,
    by: ActorRef,
    now: OffsetDateTime,
) -> Result<(), sqlx::Error> {
    sqlx::query(
        "INSERT INTO floors (id, name, default_revision_id, created_by_kind, created_by_id, created_at, updated_at) \
         VALUES ($1, $2, $3, $4, $5, $6, $6)",
    )
    .bind(id)
    .bind(name)
    .bind(default_revision_id)
    .bind(by.kind())
    .bind(by.id())
    .bind(now)
    .execute(conn)
    .await?;
    Ok(())
}

pub async fn get_floor(conn: &mut PgConnection, id: Uuid) -> Result<Option<FloorRow>, sqlx::Error> {
    sqlx::query_as(sqlx::AssertSqlSafe(format!(
        "SELECT {FLOOR_COLUMNS} FROM floors WHERE id = $1"
    )))
    .bind(id)
    .fetch_optional(conn)
    .await
}

/// The Floor of a Revision.
pub async fn floor_of_revision(
    conn: &mut PgConnection,
    revision_id: Uuid,
) -> Result<Option<Uuid>, sqlx::Error> {
    sqlx::query_scalar("SELECT floor_id FROM floor_revisions WHERE id = $1")
        .bind(revision_id)
        .fetch_optional(conn)
        .await
}

pub async fn update_floor(
    conn: &mut PgConnection,
    id: Uuid,
    name: Option<&str>,
    default_revision_id: Option<Uuid>,
    by: ActorRef,
    now: OffsetDateTime,
) -> Result<(), sqlx::Error> {
    sqlx::query(
        "UPDATE floors SET name = COALESCE($2, name), default_revision_id = COALESCE($3, default_revision_id), \
                updated_by_kind = $4, updated_by_id = $5, updated_at = $6 WHERE id = $1",
    )
    .bind(id)
    .bind(name)
    .bind(default_revision_id)
    .bind(by.kind())
    .bind(by.id())
    .bind(now)
    .execute(conn)
    .await?;
    Ok(())
}

/// Floors by `name, id`.
pub async fn list_floors(
    conn: &mut PgConnection,
    page: &Page,
) -> Result<Paged<FloorRow>, ApiError> {
    let filter = page::filter_hash("name_id", &[]);
    let (after_name, after_id) = keyset::name_id(page::after(page, &filter)?)?.unzip();
    let rows: Vec<FloorRow> = sqlx::query_as(sqlx::AssertSqlSafe(format!(
        "SELECT {FLOOR_COLUMNS} FROM floors \
         WHERE ($1::text IS NULL OR (name, id) > ($1, $2)) ORDER BY name, id LIMIT $3"
    )))
    .bind(after_name)
    .bind(after_id)
    .bind(page::fetch_size(page.limit))
    .fetch_all(conn)
    .await?;
    Ok(page::finish(rows, page.limit, &filter, |r| {
        vec![json!(r.name), json!(r.id.to_string())]
    }))
}

// ---------------------------------------------------------------- Floor Revisions

#[derive(Debug, Clone, FromRow)]
pub struct RevisionRow {
    pub id: Uuid,
    pub floor_id: Uuid,
    pub floor_name: String,
    pub number: i32,
    pub from_revision_id: Option<Uuid>,
    pub top_group_id: Uuid,
    pub frozen_at: Option<OffsetDateTime>,
    pub handoff_rounds: i32,
    pub load_on_start: Vec<String>,
    pub runtime: serde_json::Value,
    pub is_default: bool,
    pub created_by_id: Uuid,
    pub created_at: OffsetDateTime,
    pub updated_at: OffsetDateTime,
}

macro_rules! select_revisions {
    ($tail:literal) => {
        concat!(
            "SELECT r.id, r.floor_id, f.name AS floor_name, r.number, r.from_revision_id, r.top_group_id, \
                    r.frozen_at, r.handoff_rounds, r.load_on_start, r.runtime, (f.default_revision_id = r.id) AS is_default, r.created_by_id, r.created_at, \
                    r.updated_at \
             FROM floor_revisions r JOIN floors f ON f.id = r.floor_id ",
            $tail
        )
    };
}

#[allow(clippy::too_many_arguments)]
pub async fn insert_revision(
    conn: &mut PgConnection,
    id: Uuid,
    floor_id: Uuid,
    number: i32,
    from_revision_id: Option<Uuid>,
    top_group_id: Uuid,
    by: ActorRef,
    now: OffsetDateTime,
) -> Result<(), sqlx::Error> {
    sqlx::query(
        "INSERT INTO floor_revisions (id, floor_id, number, from_revision_id, top_group_id, created_by_kind, \
                created_by_id, created_at, updated_at) VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $8)",
    )
    .bind(id)
    .bind(floor_id)
    .bind(number)
    .bind(from_revision_id)
    .bind(top_group_id)
    .bind(by.kind())
    .bind(by.id())
    .bind(now)
    .execute(conn)
    .await?;
    Ok(())
}

pub async fn get_revision(
    conn: &mut PgConnection,
    id: Uuid,
) -> Result<Option<RevisionRow>, sqlx::Error> {
    sqlx::query_as(select_revisions!("WHERE r.id = $1"))
        .bind(id)
        .fetch_optional(conn)
        .await
}

/// The next number of a Floor's Revisions: `max(number) + 1`. The caller holds the Floor row lock.
pub async fn next_revision_number(
    conn: &mut PgConnection,
    floor_id: Uuid,
) -> Result<i32, sqlx::Error> {
    sqlx::query_scalar(
        "SELECT COALESCE(max(number), 0) + 1 FROM floor_revisions WHERE floor_id = $1",
    )
    .bind(floor_id)
    .fetch_one(conn)
    .await
}

#[derive(Debug, Default, Clone)]
pub struct RevisionFilter {
    pub floor_id: Option<Uuid>,
    pub from_revision_id: Option<Uuid>,
    pub frozen: Option<bool>,
    /// A Station Worker reads only its own Revision.
    pub only: Option<Uuid>,
}

/// Revisions by floor name, floor id, number.
pub async fn list_revisions(
    conn: &mut PgConnection,
    f: &RevisionFilter,
    page: &Page,
) -> Result<Paged<RevisionRow>, ApiError> {
    let (floor, from, frozen, only) = (
        f.floor_id.map(|v| v.to_string()),
        f.from_revision_id.map(|v| v.to_string()),
        f.frozen.map(|b| b.to_string()),
        f.only.map(|v| v.to_string()),
    );
    let mut filters: Vec<(&str, &str)> = Vec::new();
    for (k, v) in [
        ("floor_id", &floor),
        ("from_revision_id", &from),
        ("frozen", &frozen),
        ("only", &only),
    ] {
        if let Some(v) = v {
            filters.push((k, v));
        }
    }
    let filter = page::filter_hash("floor_name_floor_number", &filters);
    let after = keyset::floor_number(page::after(page, &filter)?)?;
    let (a_name, a_floor, a_number) = match after {
        Some((n, f, num)) => (Some(n), Some(f), Some(num)),
        None => (None, None, None),
    };
    let rows: Vec<RevisionRow> = sqlx::query_as(select_revisions!(
        "WHERE ($1::uuid IS NULL OR r.floor_id = $1) AND ($2::uuid IS NULL OR r.from_revision_id = $2) \
           AND ($3::bool IS NULL OR (r.frozen_at IS NOT NULL) = $3) AND ($4::uuid IS NULL OR r.id = $4) \
           AND ($5::text IS NULL OR (f.name, r.floor_id, r.number) > ($5, $6, $7)) \
         ORDER BY f.name, r.floor_id, r.number LIMIT $8"
    ))
    .bind(f.floor_id)
    .bind(f.from_revision_id)
    .bind(f.frozen)
    .bind(f.only)
    .bind(a_name)
    .bind(a_floor)
    .bind(a_number)
    .bind(page::fetch_size(page.limit))
    .fetch_all(conn)
    .await?;
    Ok(page::finish(rows, page.limit, &filter, |r| {
        vec![
            json!(r.floor_name),
            json!(r.floor_id.to_string()),
            json!(r.number),
        ]
    }))
}

pub async fn freeze(
    conn: &mut PgConnection,
    id: Uuid,
    now: OffsetDateTime,
) -> Result<(), sqlx::Error> {
    sqlx::query("UPDATE floor_revisions SET frozen_at = COALESCE(frozen_at, $2), updated_at = $2 WHERE id = $1")
        .bind(id)
        .bind(now)
        .execute(conn)
        .await?;
    Ok(())
}

/// Set the Revision's settings that are given (`handoff_rounds`, `load_on_start`, `runtime`), and record who changed it.
pub async fn set_settings(
    conn: &mut PgConnection,
    id: Uuid,
    handoff_rounds: Option<i32>,
    load_on_start: Option<&[String]>,
    runtime: Option<&serde_json::Value>,
    by: ActorRef,
    now: OffsetDateTime,
) -> Result<(), sqlx::Error> {
    sqlx::query(
        "UPDATE floor_revisions SET handoff_rounds = COALESCE($2, handoff_rounds), \
                load_on_start = COALESCE($6, load_on_start), runtime = COALESCE($7, runtime), updated_by_kind = $3, updated_by_id = $4, \
                updated_at = $5 \
         WHERE id = $1",
    )
    .bind(id)
    .bind(handoff_rounds)
    .bind(by.kind())
    .bind(by.id())
    .bind(now)
    .bind(load_on_start)
    .bind(runtime)
    .execute(conn)
    .await?;
    Ok(())
}

/// Record that the Revision changed (who, when).
pub async fn touch_revision(
    conn: &mut PgConnection,
    id: Uuid,
    by: ActorRef,
    now: OffsetDateTime,
) -> Result<(), sqlx::Error> {
    sqlx::query(
        "UPDATE floor_revisions SET updated_by_kind = $2, updated_by_id = $3, updated_at = $4 WHERE id = $1",
    )
    .bind(id)
    .bind(by.kind())
    .bind(by.id())
    .bind(now)
    .execute(conn)
    .await?;
    Ok(())
}

// ---------------------------------------------------------------- the tree of a Revision

type GroupTuple = (Uuid, Option<Uuid>, String, Option<Uuid>, i32);

#[derive(FromRow)]
struct TreeStation {
    id: Uuid,
    group_id: Uuid,
    name: String,
    position: i32,
    title: Option<String>,
    job: Option<String>,
    prompt: Option<String>,
    profiles: Json<Vec<Profile>>,
    skills: Vec<String>,
}

/// Load a Revision's groups and Stations as a pure `Tree`.
pub async fn load_tree(
    conn: &mut PgConnection,
    revision_id: Uuid,
    top: Uuid,
) -> Result<Tree, sqlx::Error> {
    let groups: Vec<GroupTuple> = sqlx::query_as(
        "SELECT id, parent_group_id, name, root_station_id, position FROM station_groups WHERE floor_revision_id = $1",
    )
    .bind(revision_id)
    .fetch_all(&mut *conn)
    .await?;
    let stations: Vec<TreeStation> = sqlx::query_as(
        "SELECT id, group_id, name, position, title, job, prompt, profiles, skills FROM stations \
         WHERE floor_revision_id = $1",
    )
    .bind(revision_id)
    .fetch_all(conn)
    .await?;
    Ok(Tree {
        top,
        groups: groups
            .into_iter()
            .map(|(id, parent, name, root_station, position)| Group {
                id,
                parent,
                name,
                root_station,
                position,
            })
            .collect(),
        stations: stations
            .into_iter()
            .map(|s| Station {
                id: s.id,
                group: s.group_id,
                name: s.name,
                position: s.position,
                config: StationConfig {
                    title: s.title,
                    job: s.job,
                    prompt: s.prompt,
                    profiles: s.profiles.0,
                    skills: s.skills,
                },
            })
            .collect(),
    })
}

/// Insert every group and Station of `tree` into Revision `revision_id` (a fork's copy). Groups are in parent-first
/// order; the circular references are deferred constraints, checked at commit.
pub async fn insert_tree(
    conn: &mut PgConnection,
    revision_id: Uuid,
    tree: &Tree,
    by: ActorRef,
    now: OffsetDateTime,
) -> Result<(), sqlx::Error> {
    for g in &tree.groups {
        insert_group(
            conn,
            g.id,
            revision_id,
            &g.name,
            g.parent,
            g.position,
            by,
            now,
        )
        .await?;
        if let Some(root) = g.root_station {
            set_root(conn, g.id, Some(root), by, now).await?;
        }
    }
    for s in &tree.stations {
        insert_station(
            conn,
            s.id,
            s.group,
            revision_id,
            &s.name,
            s.position,
            &s.config,
            by,
            now,
        )
        .await?;
    }
    Ok(())
}

// ---------------------------------------------------------------- Station Groups

#[derive(Debug, Clone, FromRow)]
pub struct GroupRow {
    pub id: Uuid,
    pub floor_revision_id: Uuid,
    pub name: String,
    pub parent_group_id: Option<Uuid>,
    pub root_station_id: Option<Uuid>,
    pub position: i32,
    pub created_at: OffsetDateTime,
    pub updated_at: OffsetDateTime,
}

const GROUP_COLUMNS: &str = "id, floor_revision_id, name, parent_group_id, root_station_id, position, created_at, updated_at";

#[allow(clippy::too_many_arguments)]
pub async fn insert_group(
    conn: &mut PgConnection,
    id: Uuid,
    revision_id: Uuid,
    name: &str,
    parent: Option<Uuid>,
    position: i32,
    by: ActorRef,
    now: OffsetDateTime,
) -> Result<(), sqlx::Error> {
    sqlx::query(
        "INSERT INTO station_groups (id, floor_revision_id, name, parent_group_id, position, created_by_kind, \
                created_by_id, created_at, updated_at) VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $8)",
    )
    .bind(id)
    .bind(revision_id)
    .bind(name)
    .bind(parent)
    .bind(position)
    .bind(by.kind())
    .bind(by.id())
    .bind(now)
    .execute(conn)
    .await?;
    Ok(())
}

pub async fn get_group(conn: &mut PgConnection, id: Uuid) -> Result<Option<GroupRow>, sqlx::Error> {
    sqlx::query_as(sqlx::AssertSqlSafe(format!(
        "SELECT {GROUP_COLUMNS} FROM station_groups WHERE id = $1"
    )))
    .bind(id)
    .fetch_optional(conn)
    .await
}

pub async fn set_root(
    conn: &mut PgConnection,
    group_id: Uuid,
    root: Option<Uuid>,
    by: ActorRef,
    now: OffsetDateTime,
) -> Result<(), sqlx::Error> {
    sqlx::query(
        "UPDATE station_groups SET root_station_id = $2, updated_by_kind = $3, updated_by_id = $4, updated_at = $5 \
         WHERE id = $1",
    )
    .bind(group_id)
    .bind(root)
    .bind(by.kind())
    .bind(by.id())
    .bind(now)
    .execute(conn)
    .await?;
    Ok(())
}

pub async fn update_group(
    conn: &mut PgConnection,
    id: Uuid,
    name: Option<&str>,
    position: Option<i32>,
    by: ActorRef,
    now: OffsetDateTime,
) -> Result<(), sqlx::Error> {
    sqlx::query(
        "UPDATE station_groups SET name = COALESCE($2, name), position = COALESCE($3, position), \
                updated_by_kind = $4, updated_by_id = $5, updated_at = $6 WHERE id = $1",
    )
    .bind(id)
    .bind(name)
    .bind(position)
    .bind(by.kind())
    .bind(by.id())
    .bind(now)
    .execute(conn)
    .await?;
    Ok(())
}

pub async fn delete_group(conn: &mut PgConnection, id: Uuid) -> Result<(), sqlx::Error> {
    sqlx::query("DELETE FROM station_groups WHERE id = $1")
        .bind(id)
        .execute(conn)
        .await?;
    Ok(())
}

/// Stations and child groups directly in a group.
pub async fn group_content_counts(
    conn: &mut PgConnection,
    id: Uuid,
) -> Result<(i64, i64), sqlx::Error> {
    sqlx::query_as(
        "SELECT (SELECT count(*) FROM stations WHERE group_id = $1), \
                (SELECT count(*) FROM station_groups WHERE parent_group_id = $1)",
    )
    .bind(id)
    .fetch_one(conn)
    .await
}

#[derive(Debug, Default, Clone)]
pub struct GroupFilter {
    pub floor_revision_id: Option<Uuid>,
    pub parent_group_id: Option<Uuid>,
    pub only_revision: Option<Uuid>,
}

/// Groups by floor_revision_id, position, name, id.
pub async fn list_groups(
    conn: &mut PgConnection,
    f: &GroupFilter,
    page: &Page,
) -> Result<Paged<GroupRow>, ApiError> {
    let (rev, parent, only) = (
        f.floor_revision_id.map(|v| v.to_string()),
        f.parent_group_id.map(|v| v.to_string()),
        f.only_revision.map(|v| v.to_string()),
    );
    let mut filters: Vec<(&str, &str)> = Vec::new();
    for (k, v) in [
        ("floor_revision_id", &rev),
        ("parent_group_id", &parent),
        ("only", &only),
    ] {
        if let Some(v) = v {
            filters.push((k, v));
        }
    }
    let filter = page::filter_hash("revision_position_name_id", &filters);
    let after = keyset::owner_position_name_id(page::after(page, &filter)?)?;
    let (a_rev, a_pos, a_name, a_id) = split4(after);
    let rows: Vec<GroupRow> = sqlx::query_as(
        "SELECT id, floor_revision_id, name, parent_group_id, root_station_id, position, created_at, updated_at \
         FROM station_groups \
         WHERE ($1::uuid IS NULL OR floor_revision_id = $1) AND ($2::uuid IS NULL OR parent_group_id = $2) \
           AND ($3::uuid IS NULL OR floor_revision_id = $3) \
           AND ($4::uuid IS NULL OR (floor_revision_id, position, name, id) > ($4, $5, $6, $7)) \
         ORDER BY floor_revision_id, position, name, id LIMIT $8",
    )
    .bind(f.floor_revision_id)
    .bind(f.parent_group_id)
    .bind(f.only_revision)
    .bind(a_rev)
    .bind(a_pos)
    .bind(a_name)
    .bind(a_id)
    .bind(page::fetch_size(page.limit))
    .fetch_all(conn)
    .await?;
    Ok(page::finish(rows, page.limit, &filter, |r| {
        group_keys(r.floor_revision_id, r.position, &r.name, r.id)
    }))
}

fn split4(
    a: Option<(Uuid, i32, String, Uuid)>,
) -> (Option<Uuid>, Option<i32>, Option<String>, Option<Uuid>) {
    match a {
        Some((o, p, n, i)) => (Some(o), Some(p), Some(n), Some(i)),
        None => (None, None, None, None),
    }
}

fn group_keys(owner: Uuid, position: i32, name: &str, id: Uuid) -> Vec<Value> {
    vec![
        json!(owner.to_string()),
        json!(position),
        json!(name),
        json!(id.to_string()),
    ]
}

// ---------------------------------------------------------------- Stations

#[derive(Debug, Clone, FromRow)]
pub struct StationRow {
    pub id: Uuid,
    pub group_id: Uuid,
    pub floor_revision_id: Uuid,
    pub name: String,
    pub position: i32,
    pub title: Option<String>,
    pub job: Option<String>,
    pub prompt: Option<String>,
    pub profiles: Json<Vec<Profile>>,
    pub skills: Vec<String>,
    pub is_root: bool,
    pub load: i64,
    pub handoff_load: i64,
    pub created_at: OffsetDateTime,
    pub updated_at: OffsetDateTime,
}

macro_rules! select_stations {
    ($tail:literal) => {
        concat!(
            "SELECT s.id, s.group_id, s.floor_revision_id, s.name, s.position, \
                    s.title, s.job, s.prompt, s.profiles, s.skills, \
                    EXISTS (SELECT 1 FROM station_groups g WHERE g.id = s.group_id AND g.root_station_id = s.id) AS is_root, \
                    (SELECT count(*) FROM work_items w WHERE w.supplying_station_id = s.id \
                       AND w.state IN ('in_work','paused')) AS load, \
                    (SELECT count(*) FROM work_items w WHERE w.supplying_station_id = s.id \
                       AND w.state IN ('in_handoff','pushed_back')) AS handoff_load, \
                    s.created_at, s.updated_at \
             FROM stations s ",
            $tail
        )
    };
}

#[allow(clippy::too_many_arguments)]
pub async fn insert_station(
    conn: &mut PgConnection,
    id: Uuid,
    group_id: Uuid,
    revision_id: Uuid,
    name: &str,
    position: i32,
    config: &StationConfig,
    by: ActorRef,
    now: OffsetDateTime,
) -> Result<(), sqlx::Error> {
    sqlx::query(
        "INSERT INTO stations (id, group_id, floor_revision_id, name, position, title, job, prompt, \
                profiles, skills, created_by_kind, created_by_id, created_at, updated_at) \
         VALUES ($1, $2, $3, $4, $5, $9, $10, $11, $12, $13, $6, $7, $8, $8)",
    )
    .bind(id)
    .bind(group_id)
    .bind(revision_id)
    .bind(name)
    .bind(position)
    .bind(by.kind())
    .bind(by.id())
    .bind(now)
    .bind(config.title.as_deref())
    .bind(config.job.as_deref())
    .bind(config.prompt.as_deref())
    .bind(Json(&config.profiles))
    .bind(&config.skills)
    .execute(conn)
    .await?;
    Ok(())
}

pub async fn get_station(
    conn: &mut PgConnection,
    id: Uuid,
) -> Result<Option<StationRow>, sqlx::Error> {
    sqlx::query_as(select_stations!("WHERE s.id = $1"))
        .bind(id)
        .fetch_optional(conn)
        .await
}

/// A Station's changes; `Some(None)` clears a text.
#[derive(Debug, Default, Clone)]
pub struct StationChange<'a> {
    pub name: Option<&'a str>,
    pub position: Option<i32>,
    pub title: Option<Option<&'a str>>,
    pub job: Option<Option<&'a str>>,
    pub prompt: Option<Option<&'a str>>,
    pub profiles: Option<&'a [Profile]>,
    pub skills: Option<&'a [String]>,
}

pub async fn update_station(
    conn: &mut PgConnection,
    id: Uuid,
    c: &StationChange<'_>,
    by: ActorRef,
    now: OffsetDateTime,
) -> Result<(), sqlx::Error> {
    sqlx::query(
        "UPDATE stations SET name = COALESCE($2, name), \
                position = COALESCE($3, position), updated_by_kind = $4, updated_by_id = $5, updated_at = $6, \
                title = CASE WHEN $7 THEN $8 ELSE title END, job = CASE WHEN $9 THEN $10 ELSE job END, \
                prompt = CASE WHEN $11 THEN $12 ELSE prompt END, profiles = COALESCE($13, profiles), \
                skills = COALESCE($14, skills) \
         WHERE id = $1",
    )
    .bind(id)
    .bind(c.name)
    .bind(c.position)
    .bind(by.kind())
    .bind(by.id())
    .bind(now)
    .bind(c.title.is_some())
    .bind(c.title.flatten())
    .bind(c.job.is_some())
    .bind(c.job.flatten())
    .bind(c.prompt.is_some())
    .bind(c.prompt.flatten())
    .bind(c.profiles.map(Json))
    .bind(c.skills)
    .execute(conn)
    .await?;
    Ok(())
}

pub async fn delete_station(conn: &mut PgConnection, id: Uuid) -> Result<(), sqlx::Error> {
    sqlx::query("DELETE FROM stations WHERE id = $1")
        .bind(id)
        .execute(conn)
        .await?;
    Ok(())
}

/// Service Accounts bound to a Station (its Station Workers).
pub async fn worker_count(conn: &mut PgConnection, station_id: Uuid) -> Result<i64, sqlx::Error> {
    sqlx::query_scalar("SELECT count(*) FROM service_accounts WHERE station_id = $1")
        .bind(station_id)
        .fetch_one(conn)
        .await
}

#[derive(Debug, Default, Clone)]
pub struct StationFilter {
    pub floor_revision_id: Option<Uuid>,
    pub group_id: Option<Uuid>,
    pub only_revision: Option<Uuid>,
}

/// Stations by floor_revision_id, position, name, id.
pub async fn list_stations(
    conn: &mut PgConnection,
    f: &StationFilter,
    page: &Page,
) -> Result<Paged<StationRow>, ApiError> {
    let (rev, group, only) = (
        f.floor_revision_id.map(|v| v.to_string()),
        f.group_id.map(|v| v.to_string()),
        f.only_revision.map(|v| v.to_string()),
    );
    let mut filters: Vec<(&str, &str)> = Vec::new();
    for (k, v) in [
        ("floor_revision_id", &rev),
        ("group_id", &group),
        ("only", &only),
    ] {
        if let Some(v) = v {
            filters.push((k, v));
        }
    }
    let filter = page::filter_hash("revision_position_name_id", &filters);
    let after = keyset::owner_position_name_id(page::after(page, &filter)?)?;
    let (a_rev, a_pos, a_name, a_id) = split4(after);
    let rows: Vec<StationRow> = sqlx::query_as(select_stations!(
        "WHERE ($1::uuid IS NULL OR s.floor_revision_id = $1) AND ($2::uuid IS NULL OR s.group_id = $2) \
           AND ($3::uuid IS NULL OR s.floor_revision_id = $3) \
           AND ($4::uuid IS NULL OR (s.floor_revision_id, s.position, s.name, s.id) > ($4, $5, $6, $7)) \
         ORDER BY s.floor_revision_id, s.position, s.name, s.id LIMIT $8"
    ))
    .bind(f.floor_revision_id)
    .bind(f.group_id)
    .bind(f.only_revision)
    .bind(a_rev)
    .bind(a_pos)
    .bind(a_name)
    .bind(a_id)
    .bind(page::fetch_size(page.limit))
    .fetch_all(conn)
    .await?;
    Ok(page::finish(rows, page.limit, &filter, |r| {
        group_keys(r.floor_revision_id, r.position, &r.name, r.id)
    }))
}

/// Every Station of a Revision with its `load`, for the tree view (order is applied by the caller).
pub async fn revision_stations(
    conn: &mut PgConnection,
    revision_id: Uuid,
) -> Result<Vec<StationRow>, sqlx::Error> {
    sqlx::query_as(select_stations!("WHERE s.floor_revision_id = $1"))
        .bind(revision_id)
        .fetch_all(conn)
        .await
}

pub async fn revision_groups(
    conn: &mut PgConnection,
    revision_id: Uuid,
) -> Result<Vec<GroupRow>, sqlx::Error> {
    sqlx::query_as(sqlx::AssertSqlSafe(format!(
        "SELECT {GROUP_COLUMNS} FROM station_groups WHERE floor_revision_id = $1"
    )))
    .bind(revision_id)
    .fetch_all(conn)
    .await
}
