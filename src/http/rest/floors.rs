//! Floors, Floor Revisions, Station Groups and Stations (SPEC §5.3).

use super::common::{
    Filters, IDEMPOTENCY_KEY_DOC, PageParams, Patch, ReadErrors, WriteErrors, allow, no_content,
    now, path_id, reply, write,
};
use crate::{
    app::{
        floors as app,
        floors::{GroupPatch, StationPatch},
    },
    domain::{
        error::FieldError,
        floor::Tree,
        ids::Uuid,
        policy::{self, Action, Read},
        principal::{Actor, Principal},
        station::{self, Profile, StationConfig},
        time as wire_time,
    },
    http::{
        AppState, IdempotentReply,
        auth::Authed,
        extract::{IdempotencyKey, Json, Page},
        problem::ApiError,
    },
    page_schema,
    store::{
        floors::{
            self, FloorRow, GroupFilter, GroupRow, RevisionFilter, RevisionRow, StationFilter,
            StationRow,
        },
        page::Paged,
    },
};
use axum::extract::{Path, State};
use serde::{Deserialize, Serialize};
use sqlx::PgConnection;
use std::collections::HashMap;
use utoipa::{IntoParams, ToSchema};
use utoipa_axum::{router::OpenApiRouter, routes};

pub fn router() -> OpenApiRouter<AppState> {
    OpenApiRouter::new()
        .routes(routes!(list_floors, create_floor))
        .routes(routes!(get_floor, update_floor))
        .routes(routes!(floor_heartbeat))
        .routes(routes!(list_floor_revisions, fork_floor_revision))
        .routes(routes!(get_floor_revision, update_floor_revision))
        .routes(routes!(list_station_groups, create_station_group))
        .routes(routes!(
            get_station_group,
            update_station_group,
            delete_station_group
        ))
        .routes(routes!(list_stations, create_station))
        .routes(routes!(get_station, update_station, delete_station))
}

// ---------------------------------------------------------------- reading rights

fn own_revision(p: &Principal) -> Option<Uuid> {
    match p.actor {
        Actor::StationWorker {
            floor_revision_id, ..
        } => Some(floor_revision_id),
        _ => None,
    }
}

/// May the caller read the structure of Revision `revision_id`? A Station Worker reads only its own: another is
/// `404`; a missing scope is `403`.
fn may_read(p: &Principal, revision_id: Uuid) -> Result<(), ApiError> {
    let action = Action::Read(Read::FloorStructure {
        floor_revision_id: revision_id,
    });
    if policy::authorize(p, &action).is_allowed() {
        return Ok(());
    }
    match own_revision(p) {
        Some(own) if own != revision_id => Err(ApiError::not_found()),
        _ => Err(ApiError::forbidden(
            "The credential does not allow reading Floors.",
        )),
    }
}

/// The gate of a collection: who may list, and the Revision a Station Worker is limited to.
fn list_gate(p: &Principal) -> Result<Option<Uuid>, ApiError> {
    let only = own_revision(p);
    allow(
        p,
        &Action::Read(Read::FloorStructure {
            floor_revision_id: only.unwrap_or_else(Uuid::nil),
        }),
        "reading Floors",
    )?;
    Ok(only)
}

// ---------------------------------------------------------------- outputs

#[derive(Debug, Serialize, ToSchema)]
pub struct FloorOut {
    pub id: String,
    /// Always `floor`.
    pub kind: &'static str,
    pub name: String,
    pub default_revision_id: String,
    /// What Matara hears of the Floor's floor-services (ADR-0026).
    pub floor_services: FloorServicesOut,
    pub created_at: String,
    pub updated_at: String,
}

/// The link between Matara and a Floor's floor-services, as Matara records it from floor-services' heartbeats
/// (ADR-0026). While the link is down Matara judges none of the Floor's runners.
#[derive(Debug, Serialize, ToSchema)]
pub struct FloorServicesOut {
    /// When Matara last heard floor-services' heartbeat; `null` before the first.
    pub heard_at: Option<String>,
    /// Since when it is heard without a gap of more than 20 s; `null` before the first heartbeat.
    pub up_since: Option<String>,
    /// When Matara found floor-services silent (no heartbeat for 20 s); `null` while it is heard. While it is
    /// set, no runner of the Floor is judged.
    pub down_since: Option<String>,
}

impl From<FloorRow> for FloorOut {
    fn from(r: FloorRow) -> Self {
        FloorOut {
            id: r.id.to_string(),
            kind: "floor",
            name: r.name,
            default_revision_id: r.default_revision_id.to_string(),
            floor_services: FloorServicesOut {
                heard_at: r.floor_services_heard_at.map(wire_time::format),
                up_since: r.floor_services_up_since.map(wire_time::format),
                down_since: r.floor_services_down_since.map(wire_time::format),
            },
            created_at: wire_time::format(r.created_at),
            updated_at: wire_time::format(r.updated_at),
        }
    }
}

#[derive(Debug, Serialize, ToSchema)]
pub struct FloorRevisionOut {
    pub id: String,
    /// Always `floor_revision`.
    pub kind: &'static str,
    pub floor_id: String,
    pub number: i32,
    pub from_revision_id: Option<String>,
    pub top_group_id: String,
    pub is_default: bool,
    /// Set when the first Work Order is submitted to the Revision; a frozen Revision refuses every change.
    pub frozen_at: Option<String>,
    /// How many times a Station may push back on a Work Item in handoff before it must commit (default 5).
    pub handoff_rounds: i32,
    /// Skill names each session of the Revision's Stations loads first (default empty). Revision Skills or harness
    /// built-ins; a name the Station lacks is skipped.
    pub load_on_start: Vec<String>,
    /// Settings of the components that run the Floor, keyed by component name (default `{}`), e.g.
    /// `{"docker": {"image": "..."}}`. Matara stores and returns it and reads nothing inside; each component reads its
    /// own key.
    #[schema(value_type = Object)]
    pub runtime: serde_json::Value,
    pub created_by_id: String,
    pub created_at: String,
    pub updated_at: String,
}

impl From<&RevisionRow> for FloorRevisionOut {
    fn from(r: &RevisionRow) -> Self {
        FloorRevisionOut {
            id: r.id.to_string(),
            kind: "floor_revision",
            floor_id: r.floor_id.to_string(),
            number: r.number,
            from_revision_id: r.from_revision_id.map(|i| i.to_string()),
            top_group_id: r.top_group_id.to_string(),
            is_default: r.is_default,
            frozen_at: r.frozen_at.map(wire_time::format),
            handoff_rounds: r.handoff_rounds,
            load_on_start: r.load_on_start.clone(),
            runtime: r.runtime.clone(),
            created_by_id: r.created_by_id.to_string(),
            created_at: wire_time::format(r.created_at),
            updated_at: wire_time::format(r.updated_at),
        }
    }
}

#[derive(Debug, Serialize, ToSchema)]
pub struct StationGroupOut {
    pub id: String,
    /// Always `station_group`.
    pub kind: &'static str,
    pub name: String,
    pub floor_revision_id: String,
    pub parent_group_id: Option<String>,
    pub root_station_id: Option<String>,
    pub position: i32,
    pub created_at: String,
    pub updated_at: String,
}

impl From<GroupRow> for StationGroupOut {
    fn from(r: GroupRow) -> Self {
        StationGroupOut {
            id: r.id.to_string(),
            kind: "station_group",
            name: r.name,
            floor_revision_id: r.floor_revision_id.to_string(),
            parent_group_id: r.parent_group_id.map(|i| i.to_string()),
            root_station_id: r.root_station_id.map(|i| i.to_string()),
            position: r.position,
            created_at: wire_time::format(r.created_at),
            updated_at: wire_time::format(r.updated_at),
        }
    }
}

#[derive(Debug, Serialize, ToSchema)]
pub struct StationOut {
    pub id: String,
    /// Always `station`.
    pub kind: &'static str,
    pub name: String,
    pub floor_revision_id: String,
    pub group_id: String,
    pub position: i32,
    pub title: Option<String>,
    pub job: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    #[schema(value_type = Option<String>, required = false)]
    pub prompt: Option<Option<String>>,
    pub profiles: Vec<ProfileDoc>,
    /// Names of the Skills of the Revision this Station uses.
    pub skills: Vec<String>,
    pub is_root: bool,
    /// Derived from the structure, never stored: a Root Station sends to the other Stations of its group, then the
    /// Root Stations of the groups directly in it; any other Station sends to none.
    pub sends_to_ids: Vec<String>,
    /// Work Items it supplies that are `in_work` or `paused`. A count, not a limit: Matara starts every item at
    /// once, and whoever runs the Station decides how many it works on at a time.
    pub load: i64,
    /// Work Items it supplies that are `in_handoff` or `pushed_back`.
    pub handoff_load: i64,
    pub created_at: String,
    pub updated_at: String,
}

#[derive(Debug, Clone, Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct ProfileDoc {
    pub name: String,
    pub harness: String,
    /// The harness's settings, an object of at most 65,536 bytes as JSON, `{}` when not given. Matara stores it as
    /// given; the runner's adapter for the harness reads it. For `claude_code`: `settings_json` (Claude Code's
    /// settings.json), `subagents` (default true) and `builtin_skills` (Claude Code's bundled skills enabled for the
    /// Station).
    #[serde(default = "station::no_harness_settings")]
    #[schema(value_type = Object)]
    pub harness_settings: serde_json::Value,
    pub model: String,
    #[serde(default)]
    pub effort: Option<String>,
    pub when: String,
    #[serde(default)]
    pub cost_hint: Option<String>,
    #[serde(default)]
    pub recommended: bool,
}

impl From<ProfileDoc> for Profile {
    fn from(p: ProfileDoc) -> Self {
        Profile {
            name: p.name,
            harness: p.harness,
            harness_settings: p.harness_settings,
            model: p.model,
            effort: p.effort,
            when: p.when,
            cost_hint: p.cost_hint,
            recommended: p.recommended,
        }
    }
}

impl From<Profile> for ProfileDoc {
    fn from(p: Profile) -> Self {
        ProfileDoc {
            name: p.name,
            harness: p.harness,
            harness_settings: p.harness_settings,
            model: p.model,
            effort: p.effort,
            when: p.when,
            cost_hint: p.cost_hint,
            recommended: p.recommended,
        }
    }
}

fn profiles_in(v: &Option<Vec<ProfileDoc>>) -> Vec<Profile> {
    v.iter().flatten().cloned().map(Into::into).collect()
}

fn sees_prompt(p: &Principal, station_id: Uuid) -> bool {
    policy::authorize(p, &Action::Read(Read::StationPrompt { station_id })).is_allowed()
}

fn station_out(p: &Principal, r: StationRow, sends_to: Vec<Uuid>) -> StationOut {
    let prompt = sees_prompt(p, r.id).then_some(r.prompt);
    StationOut {
        id: r.id.to_string(),
        kind: "station",
        name: r.name,
        floor_revision_id: r.floor_revision_id.to_string(),
        group_id: r.group_id.to_string(),
        position: r.position,
        title: r.title,
        job: r.job,
        prompt,
        profiles: r.profiles.0.into_iter().map(Into::into).collect(),
        skills: r.skills,
        is_root: r.is_root,
        sends_to_ids: sends_to.into_iter().map(|i| i.to_string()).collect(),
        load: r.load,
        handoff_load: r.handoff_load,
        created_at: wire_time::format(r.created_at),
        updated_at: wire_time::format(r.updated_at),
    }
}

#[derive(Debug, Serialize, ToSchema)]
pub struct FloorRevisionTreeOut {
    #[serde(flatten)]
    pub revision: FloorRevisionOut,
    /// Depth-first from the top group; siblings by position, name, id.
    pub groups: Vec<StationGroupOut>,
    /// A group's Stations before its subgroups'; by position, name, id.
    pub stations: Vec<StationOut>,
}

page_schema!(FloorPage, FloorOut);
page_schema!(FloorRevisionPage, FloorRevisionOut);
page_schema!(StationGroupPage, StationGroupOut);
page_schema!(StationPage, StationOut);

async fn tree_out(
    conn: &mut PgConnection,
    p: &Principal,
    rev: &RevisionRow,
) -> Result<FloorRevisionTreeOut, ApiError> {
    let tree = floors::load_tree(conn, rev.id, rev.top_group_id).await?;
    let mut groups: HashMap<Uuid, GroupRow> = floors::revision_groups(conn, rev.id)
        .await?
        .into_iter()
        .map(|g| (g.id, g))
        .collect();
    let mut stations: HashMap<Uuid, StationRow> = floors::revision_stations(conn, rev.id)
        .await?
        .into_iter()
        .map(|s| (s.id, s))
        .collect();
    let sends = tree.sends_to_all();
    Ok(FloorRevisionTreeOut {
        revision: rev.into(),
        groups: tree
            .ordered_groups()
            .into_iter()
            .filter_map(|g| groups.remove(&g.id).map(Into::into))
            .collect(),
        stations: tree
            .ordered_stations()
            .into_iter()
            .filter_map(|s| {
                let sends_to = sends.get(&s.id).cloned().unwrap_or_default();
                stations.remove(&s.id).map(|r| station_out(p, r, sends_to))
            })
            .collect(),
    })
}

/// Stations with `sends_to_ids`, loading each distinct Revision's tree once.
async fn station_outs(
    conn: &mut PgConnection,
    p: &Principal,
    rows: Vec<StationRow>,
) -> Result<Vec<StationOut>, ApiError> {
    let mut trees: HashMap<Uuid, Tree> = HashMap::new();
    let mut out = Vec::with_capacity(rows.len());
    for r in rows {
        if let std::collections::hash_map::Entry::Vacant(slot) = trees.entry(r.floor_revision_id) {
            let rev = floors::get_revision(conn, r.floor_revision_id)
                .await?
                .ok_or_else(ApiError::internal)?;
            slot.insert(floors::load_tree(conn, rev.id, rev.top_group_id).await?);
        }
        let sends = trees[&r.floor_revision_id].sends_to(r.id);
        out.push(station_out(p, r, sends));
    }
    Ok(out)
}

// ---------------------------------------------------------------- Floors

/// Floors.
///
/// Ordered by `name`, then `id`.
#[utoipa::path(
    get, path = "/floors", tag = "floors", operation_id = "listFloors",
    security(("bearer" = [])), params(PageParams),
    responses((status = 200, description = "A page of Floors, ordered by name, then id", body = FloorPage), ReadErrors)
)]
pub async fn list_floors(
    State(state): State<AppState>,
    Authed(p): Authed,
    page: Page,
) -> Result<Json<Paged<FloorOut>>, ApiError> {
    if list_gate(&p)?.is_some() {
        return Err(ApiError::forbidden(
            "A Station Worker does not list Floors.",
        ));
    }
    let mut conn = state.pool.acquire().await?;
    let rows = floors::list_floors(&mut conn, &page).await?;
    Ok(Json(Paged {
        data: rows.data.into_iter().map(Into::into).collect(),
        next_cursor: rows.next_cursor,
    }))
}

#[derive(Debug, Clone, Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct CreateFloorBody {
    pub name: String,
    /// Key of the first Revision's top group; default: the name as a key, else `top`.
    pub top_group_name: Option<String>,
}

/// Create a Floor with its first Revision (only its top group), as the Default Revision.
#[utoipa::path(
    post, path = "/floors", tag = "floors", operation_id = "createFloor",
    security(("bearer" = [])),
    params(("Idempotency-Key" = String, Header, description = IDEMPOTENCY_KEY_DOC)),
    request_body = CreateFloorBody,
    responses((status = 201, description = "The Floor created", body = FloorOut), WriteErrors)
)]
pub async fn create_floor(
    State(state): State<AppState>,
    Authed(p): Authed,
    key: IdempotencyKey,
    Json(body): Json<CreateFloorBody>,
) -> Result<IdempotentReply, ApiError> {
    let principal = p.clone();
    let b = body.clone();
    write(&state, &p, key, "POST", "/floors", &body, move |conn| {
        let (principal, b) = (principal.clone(), b.clone());
        Box::pin(async move {
            let row = app::create_floor(
                conn,
                &principal,
                &b.name,
                b.top_group_name.as_deref(),
                now(),
            )
            .await?;
            reply(201, &FloorOut::from(row))
        })
    })
    .await
}

/// A Floor.
///
/// A Station Worker reads the Floor of its own Revision only; any other Floor is 404 for it.
#[utoipa::path(
    get, path = "/floors/{id}", tag = "floors", operation_id = "getFloor",
    security(("bearer" = [])),
    params(("id" = String, Path, description = "Floor id")),
    responses((status = 200, description = "The Floor", body = FloorOut), ReadErrors)
)]
pub async fn get_floor(
    State(state): State<AppState>,
    Authed(p): Authed,
    Path(id): Path<String>,
) -> Result<Json<FloorOut>, ApiError> {
    let id = path_id(&id)?;
    let mut conn = state.pool.acquire().await?;
    match own_revision(&p) {
        Some(own) => {
            if floors::floor_of_revision(&mut conn, own).await? != Some(id) {
                return Err(ApiError::not_found());
            }
            may_read(&p, own)?;
        }
        None => {
            list_gate(&p)?;
        }
    }
    let row = floors::get_floor(&mut conn, id)
        .await?
        .ok_or_else(ApiError::not_found)?;
    Ok(Json(row.into()))
}

#[derive(Debug, Clone, Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct UpdateFloorBody {
    #[serde(default, skip_serializing_if = "Patch::is_absent")]
    #[schema(value_type = Option<String>)]
    pub name: Patch<String>,
    /// A Revision of this Floor with a Root Station in every group.
    #[serde(default, skip_serializing_if = "Patch::is_absent")]
    #[schema(value_type = Option<String>, format = "uuid")]
    pub default_revision_id: Patch<Uuid>,
}

/// Rename a Floor or set its Default Revision.
#[utoipa::path(
    patch, path = "/floors/{id}", tag = "floors", operation_id = "updateFloor",
    security(("bearer" = [])),
    params(("id" = String, Path, description = "Floor id"),
           ("Idempotency-Key" = String, Header, description = IDEMPOTENCY_KEY_DOC)),
    request_body = UpdateFloorBody,
    responses((status = 200, description = "The Floor changed", body = FloorOut), WriteErrors)
)]
pub async fn update_floor(
    State(state): State<AppState>,
    Authed(p): Authed,
    key: IdempotencyKey,
    Path(id): Path<String>,
    Json(body): Json<UpdateFloorBody>,
) -> Result<IdempotentReply, ApiError> {
    let id = path_id(&id)?;
    let principal = p.clone();
    let b = body.clone();
    write(
        &state,
        &p,
        key,
        "PATCH",
        &format!("/floors/{id}"),
        &body,
        move |conn| {
            let (principal, b) = (principal.clone(), b.clone());
            Box::pin(async move {
                let mut errors = Vec::new();
                let name = b.name.required("/name", "name").unwrap_or_else(|e| {
                    errors.push(e);
                    None
                });
                let default = b
                    .default_revision_id
                    .required("/default_revision_id", "default_revision_id")
                    .unwrap_or_else(|e| {
                        errors.push(e);
                        None
                    });
                if !errors.is_empty() {
                    return Err(ApiError::invalid_field(errors));
                }
                let row = app::update_floor(conn, &principal, id, name.as_deref(), default, now())
                    .await?;
                reply(200, &FloorOut::from(row))
            })
        },
    )
    .await
}

// ---------------------------------------------------------------- Floor Revisions

#[derive(IntoParams)]
#[into_params(parameter_in = Query)]
#[allow(dead_code)]
struct RevisionFilterParams {
    floor_id: Option<String>,
    from_revision_id: Option<String>,
    /// `true`: frozen Revisions only; `false`: unfrozen only.
    frozen: Option<bool>,
}

/// Floor Revisions.
///
/// Ordered by Floor name, Floor id, then number. A Station Worker sees only its own.
#[utoipa::path(
    get, path = "/floor_revisions", tag = "floors", operation_id = "listFloorRevisions",
    security(("bearer" = [])), params(PageParams, RevisionFilterParams),
    responses((status = 200, description = "A page of Revisions, ordered by Floor name, Floor id, number", body = FloorRevisionPage), ReadErrors)
)]
pub async fn list_floor_revisions(
    State(state): State<AppState>,
    Authed(p): Authed,
    page: Page,
    filters: Filters,
) -> Result<Json<Paged<FloorRevisionOut>>, ApiError> {
    let only = list_gate(&p)?;
    let f = RevisionFilter {
        floor_id: filters.id("floor_id")?,
        from_revision_id: filters.id("from_revision_id")?,
        frozen: filters.bool("frozen")?,
        only,
    };
    let mut conn = state.pool.acquire().await?;
    let rows = floors::list_revisions(&mut conn, &f, &page).await?;
    Ok(Json(Paged {
        data: rows.data.iter().map(Into::into).collect(),
        next_cursor: rows.next_cursor,
    }))
}

#[derive(Debug, Clone, Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct ForkBody {
    #[schema(value_type = String, format = "uuid")]
    pub from_revision_id: Uuid,
}

/// Fork a Revision (frozen or not): copies groups, Stations, positions and Root Stations as new
/// records. The new Revision is not frozen and not the Default.
#[utoipa::path(
    post, path = "/floor_revisions", tag = "floors", operation_id = "forkFloorRevision",
    security(("bearer" = [])),
    params(("Idempotency-Key" = String, Header, description = IDEMPOTENCY_KEY_DOC)),
    request_body = ForkBody,
    responses((status = 201, description = "The new Revision, with its tree", body = FloorRevisionTreeOut), WriteErrors)
)]
pub async fn fork_floor_revision(
    State(state): State<AppState>,
    Authed(p): Authed,
    key: IdempotencyKey,
    Json(body): Json<ForkBody>,
) -> Result<IdempotentReply, ApiError> {
    let principal = p.clone();
    let from = body.from_revision_id;
    write(
        &state,
        &p,
        key,
        "POST",
        "/floor_revisions",
        &body,
        move |conn| {
            let principal = principal.clone();
            Box::pin(async move {
                let id = app::fork(conn, &principal, from, now()).await?;
                let rev = floors::get_revision(conn, id)
                    .await?
                    .ok_or_else(ApiError::internal)?;
                reply(201, &tree_out(conn, &principal, &rev).await?)
            })
        },
    )
    .await
}

#[derive(Debug, Clone, Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct UpdateRevisionBody {
    /// 0 or more: how many times a Station may push back on a Work Item in handoff before it must commit.
    #[serde(default, skip_serializing_if = "Patch::is_absent")]
    #[schema(value_type = Option<i64>)]
    pub handoff_rounds: Patch<i64>,
    /// Skill names each session of the Revision's Stations loads first, in this order: at most 25, each a Key, none twice. A
    /// name may be a Revision Skill or a built-in skill of the harness; Matara does not check which. The runner loads
    /// those the Station has (or tells the agent to, where its harness cannot) and skips the rest.
    #[serde(default, skip_serializing_if = "Patch::is_absent")]
    #[schema(value_type = Option<Vec<String>>)]
    pub load_on_start: Patch<Vec<String>>,
    /// An object keyed by component name, of at most 65,536 bytes as JSON; replaces the whole object. Matara checks
    /// nothing inside: the component named by a key reads and validates its own (e.g. `{"docker": {"image": "..."}}`).
    #[serde(default, skip_serializing_if = "Patch::is_absent")]
    #[schema(value_type = Option<Object>)]
    pub runtime: Patch<serde_json::Value>,
}

/// Change an unfrozen Revision's settings.
#[utoipa::path(
    patch, path = "/floor_revisions/{id}", tag = "floors", operation_id = "updateFloorRevision",
    security(("bearer" = [])),
    params(("id" = String, Path, description = "Floor Revision id"),
           ("Idempotency-Key" = String, Header, description = IDEMPOTENCY_KEY_DOC)),
    request_body = UpdateRevisionBody,
    responses((status = 200, description = "The Revision changed, with its tree", body = FloorRevisionTreeOut), WriteErrors)
)]
pub async fn update_floor_revision(
    State(state): State<AppState>,
    Authed(p): Authed,
    key: IdempotencyKey,
    Path(id): Path<String>,
    Json(body): Json<UpdateRevisionBody>,
) -> Result<IdempotentReply, ApiError> {
    let id = path_id(&id)?;
    let principal = p.clone();
    let b = body.clone();
    write(
        &state,
        &p,
        key,
        "PATCH",
        &format!("/floor_revisions/{id}"),
        &body,
        move |conn| {
            let (principal, b) = (principal.clone(), b.clone());
            Box::pin(async move {
                let rounds = b
                    .handoff_rounds
                    .required("/handoff_rounds", "handoff_rounds")
                    .map_err(ApiError::field)?;
                let load = b
                    .load_on_start
                    .required("/load_on_start", "load_on_start")
                    .map_err(ApiError::field)?;
                let runtime = b
                    .runtime
                    .required("/runtime", "runtime")
                    .map_err(ApiError::field)?;
                let rev = app::update_revision(conn, &principal, id, rounds, load, runtime, now())
                    .await?;
                reply(200, &tree_out(conn, &principal, &rev).await?)
            })
        },
    )
    .await
}

/// A Floor Revision with its groups and Stations. A Station Worker reads its own Revision only.
#[utoipa::path(
    get, path = "/floor_revisions/{id}", tag = "floors", operation_id = "getFloorRevision",
    security(("bearer" = [])),
    params(("id" = String, Path, description = "Floor Revision id")),
    responses((status = 200, description = "The Revision with its tree", body = FloorRevisionTreeOut), ReadErrors)
)]
pub async fn get_floor_revision(
    State(state): State<AppState>,
    Authed(p): Authed,
    Path(id): Path<String>,
) -> Result<Json<FloorRevisionTreeOut>, ApiError> {
    let id = path_id(&id)?;
    may_read(&p, id)?;
    let mut conn = state.pool.acquire().await?;
    let rev = floors::get_revision(&mut conn, id)
        .await?
        .ok_or_else(ApiError::not_found)?;
    Ok(Json(tree_out(&mut conn, &p, &rev).await?))
}

// ---------------------------------------------------------------- Station Groups

#[derive(IntoParams)]
#[into_params(parameter_in = Query)]
#[allow(dead_code)]
struct GroupFilterParams {
    floor_revision_id: Option<String>,
    parent_group_id: Option<String>,
}

/// Station Groups.
///
/// Ordered by Revision id, position, name, then id.
#[utoipa::path(
    get, path = "/station_groups", tag = "floors", operation_id = "listStationGroups",
    security(("bearer" = [])), params(PageParams, GroupFilterParams),
    responses((status = 200, description = "A page of groups, ordered by floor_revision_id, position, name, id", body = StationGroupPage), ReadErrors)
)]
pub async fn list_station_groups(
    State(state): State<AppState>,
    Authed(p): Authed,
    page: Page,
    filters: Filters,
) -> Result<Json<Paged<StationGroupOut>>, ApiError> {
    let only_revision = list_gate(&p)?;
    let f = GroupFilter {
        floor_revision_id: filters.id("floor_revision_id")?,
        parent_group_id: filters.id("parent_group_id")?,
        only_revision,
    };
    let mut conn = state.pool.acquire().await?;
    let rows = floors::list_groups(&mut conn, &f, &page).await?;
    Ok(Json(Paged {
        data: rows.data.into_iter().map(Into::into).collect(),
        next_cursor: rows.next_cursor,
    }))
}

#[derive(Debug, Clone, Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct CreateGroupBody {
    /// A key: `^[a-z][a-z0-9-]*$`, at most 64 characters; unique in the Revision.
    pub name: String,
    #[schema(value_type = String, format = "uuid")]
    pub parent_group_id: Uuid,
    /// Default 0.
    pub position: Option<i64>,
}

/// Create a Station Group under a parent group of an unfrozen Revision.
///
/// The group has no Root Station until its first Station is created; a Revision with such a group cannot receive
/// Work Orders (submission refuses it with 409).
#[utoipa::path(
    post, path = "/station_groups", tag = "floors", operation_id = "createStationGroup",
    security(("bearer" = [])),
    params(("Idempotency-Key" = String, Header, description = IDEMPOTENCY_KEY_DOC)),
    request_body = CreateGroupBody,
    responses((status = 201, description = "The group created", body = StationGroupOut), WriteErrors)
)]
pub async fn create_station_group(
    State(state): State<AppState>,
    Authed(p): Authed,
    key: IdempotencyKey,
    Json(body): Json<CreateGroupBody>,
) -> Result<IdempotentReply, ApiError> {
    let principal = p.clone();
    let b = body.clone();
    write(
        &state,
        &p,
        key,
        "POST",
        "/station_groups",
        &body,
        move |conn| {
            let (principal, b) = (principal.clone(), b.clone());
            Box::pin(async move {
                let row = app::create_group(
                    conn,
                    &principal,
                    &b.name,
                    b.parent_group_id,
                    b.position,
                    now(),
                )
                .await?;
                reply(201, &StationGroupOut::from(row))
            })
        },
    )
    .await
}

async fn group_for_read(state: &AppState, p: &Principal, id: &str) -> Result<GroupRow, ApiError> {
    let id = path_id(id)?;
    let mut conn = state.pool.acquire().await?;
    let row = floors::get_group(&mut conn, id)
        .await?
        .ok_or_else(ApiError::not_found)?;
    may_read(p, row.floor_revision_id)?;
    Ok(row)
}

/// A Station Group.
#[utoipa::path(
    get, path = "/station_groups/{id}", tag = "floors", operation_id = "getStationGroup",
    security(("bearer" = [])),
    params(("id" = String, Path, description = "Station Group id")),
    responses((status = 200, description = "The group", body = StationGroupOut), ReadErrors)
)]
pub async fn get_station_group(
    State(state): State<AppState>,
    Authed(p): Authed,
    Path(id): Path<String>,
) -> Result<Json<StationGroupOut>, ApiError> {
    Ok(Json(group_for_read(&state, &p, &id).await?.into()))
}

#[derive(Debug, Clone, Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct UpdateGroupBody {
    #[serde(default, skip_serializing_if = "Patch::is_absent")]
    #[schema(value_type = Option<String>)]
    pub name: Patch<String>,
    #[serde(default, skip_serializing_if = "Patch::is_absent")]
    #[schema(value_type = Option<i64>)]
    pub position: Patch<i64>,
    /// A Station directly in this group.
    #[serde(default, skip_serializing_if = "Patch::is_absent")]
    #[schema(value_type = Option<String>, format = "uuid")]
    pub root_station_id: Patch<Uuid>,
}

/// Change a group of an unfrozen Revision.
#[utoipa::path(
    patch, path = "/station_groups/{id}", tag = "floors", operation_id = "updateStationGroup",
    security(("bearer" = [])),
    params(("id" = String, Path, description = "Station Group id"),
           ("Idempotency-Key" = String, Header, description = IDEMPOTENCY_KEY_DOC)),
    request_body = UpdateGroupBody,
    responses((status = 200, description = "The group changed", body = StationGroupOut), WriteErrors)
)]
pub async fn update_station_group(
    State(state): State<AppState>,
    Authed(p): Authed,
    key: IdempotencyKey,
    Path(id): Path<String>,
    Json(body): Json<UpdateGroupBody>,
) -> Result<IdempotentReply, ApiError> {
    let id = path_id(&id)?;
    let principal = p.clone();
    let b = body.clone();
    write(
        &state,
        &p,
        key,
        "PATCH",
        &format!("/station_groups/{id}"),
        &body,
        move |conn| {
            let (principal, b) = (principal.clone(), b.clone());
            Box::pin(async move {
                let mut errors: Vec<FieldError> = Vec::new();
                fn take<T>(
                    r: Result<Option<T>, FieldError>,
                    errors: &mut Vec<FieldError>,
                ) -> Option<T> {
                    r.unwrap_or_else(|e| {
                        errors.push(e);
                        None
                    })
                }
                let patch = GroupPatch {
                    name: take(b.name.required("/name", "name"), &mut errors),
                    position: take(b.position.required("/position", "position"), &mut errors),
                    root_station_id: take(
                        b.root_station_id
                            .required("/root_station_id", "root_station_id"),
                        &mut errors,
                    ),
                };
                if !errors.is_empty() {
                    return Err(ApiError::invalid_field(errors));
                }
                let row = app::update_group(conn, &principal, id, &patch, now()).await?;
                reply(200, &StationGroupOut::from(row))
            })
        },
    )
    .await
}

/// Delete an empty group that is not the top group, of an unfrozen Revision.
#[utoipa::path(
    delete, path = "/station_groups/{id}", tag = "floors", operation_id = "deleteStationGroup",
    security(("bearer" = [])),
    params(("id" = String, Path, description = "Station Group id"),
           ("Idempotency-Key" = String, Header, description = IDEMPOTENCY_KEY_DOC)),
    responses((status = 204, description = "The group is deleted"), WriteErrors)
)]
pub async fn delete_station_group(
    State(state): State<AppState>,
    Authed(p): Authed,
    key: IdempotencyKey,
    Path(id): Path<String>,
) -> Result<IdempotentReply, ApiError> {
    let id = path_id(&id)?;
    let principal = p.clone();
    write(
        &state,
        &p,
        key,
        "DELETE",
        &format!("/station_groups/{id}"),
        &(),
        move |conn| {
            let principal = principal.clone();
            Box::pin(async move {
                app::delete_group(conn, &principal, id).await?;
                Ok(no_content())
            })
        },
    )
    .await
}

// ---------------------------------------------------------------- Stations

#[derive(IntoParams)]
#[into_params(parameter_in = Query)]
#[allow(dead_code)]
struct StationFilterParams {
    floor_revision_id: Option<String>,
    group_id: Option<String>,
}

/// Stations.
///
/// Ordered by Revision id, position, name, then id.
#[utoipa::path(
    get, path = "/stations", tag = "floors", operation_id = "listStations",
    security(("bearer" = [])), params(PageParams, StationFilterParams),
    responses((status = 200, description = "A page of Stations, ordered by floor_revision_id, position, name, id", body = StationPage), ReadErrors)
)]
pub async fn list_stations(
    State(state): State<AppState>,
    Authed(p): Authed,
    page: Page,
    filters: Filters,
) -> Result<Json<Paged<StationOut>>, ApiError> {
    let only_revision = list_gate(&p)?;
    let f = StationFilter {
        floor_revision_id: filters.id("floor_revision_id")?,
        group_id: filters.id("group_id")?,
        only_revision,
    };
    let mut conn = state.pool.acquire().await?;
    let rows = floors::list_stations(&mut conn, &f, &page).await?;
    Ok(Json(Paged {
        data: station_outs(&mut conn, &p, rows.data).await?,
        next_cursor: rows.next_cursor,
    }))
}

#[derive(Debug, Clone, Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct CreateStationBody {
    /// A key: `^[a-z][a-z0-9-]*$`, at most 64 characters; unique in the Revision.
    pub name: String,
    #[schema(value_type = String, format = "uuid")]
    pub group_id: Uuid,
    /// Default 0.
    pub position: Option<i64>,
    /// A display name, at most 200 characters.
    pub title: Option<String>,
    /// What the Station does, for the Stations that send to it; at most 500 characters.
    pub job: Option<String>,
    /// The Station's private instructions to its agent; at most 10,000 characters.
    pub prompt: Option<String>,
    /// Run profiles in order; a non-empty list has exactly one `recommended` profile.
    pub profiles: Option<Vec<ProfileDoc>>,
    /// Names of Skills of the same Revision, each at most once; at most 100.
    pub skills: Option<Vec<String>>,
}

/// Create a Station in a group of an unfrozen Revision. The first Station of a group becomes its Root Station.
#[utoipa::path(
    post, path = "/stations", tag = "floors", operation_id = "createStation",
    security(("bearer" = [])),
    params(("Idempotency-Key" = String, Header, description = IDEMPOTENCY_KEY_DOC)),
    request_body = CreateStationBody,
    responses((status = 201, description = "The Station created", body = StationOut), WriteErrors)
)]
pub async fn create_station(
    State(state): State<AppState>,
    Authed(p): Authed,
    key: IdempotencyKey,
    Json(body): Json<CreateStationBody>,
) -> Result<IdempotentReply, ApiError> {
    let principal = p.clone();
    let b = body.clone();
    write(&state, &p, key, "POST", "/stations", &body, move |conn| {
        let (principal, b) = (principal.clone(), b.clone());
        Box::pin(async move {
            let row = app::create_station(
                conn,
                &principal,
                &b.name,
                b.group_id,
                b.position,
                &StationConfig {
                    title: b.title.clone(),
                    job: b.job.clone(),
                    prompt: b.prompt.clone(),
                    profiles: profiles_in(&b.profiles),
                    skills: b.skills.clone().unwrap_or_default(),
                },
                now(),
            )
            .await?;
            reply(201, &one_station(conn, &principal, row).await?)
        })
    })
    .await
}

async fn one_station(
    conn: &mut PgConnection,
    p: &Principal,
    row: StationRow,
) -> Result<StationOut, ApiError> {
    station_outs(conn, p, vec![row])
        .await?
        .pop()
        .ok_or_else(ApiError::internal)
}

/// A Station, with `load` and `sends_to_ids`.
///
/// A Station Worker reads the `prompt` of its own Station only; for any other Station of its Revision the field
/// is absent. Users and Service Accounts that may read the Floor read every field.
#[utoipa::path(
    get, path = "/stations/{id}", tag = "floors", operation_id = "getStation",
    security(("bearer" = [])),
    params(("id" = String, Path, description = "Station id")),
    responses((status = 200, description = "The Station", body = StationOut), ReadErrors)
)]
pub async fn get_station(
    State(state): State<AppState>,
    Authed(p): Authed,
    Path(id): Path<String>,
) -> Result<Json<StationOut>, ApiError> {
    let id = path_id(&id)?;
    let mut conn = state.pool.acquire().await?;
    let row = floors::get_station(&mut conn, id)
        .await?
        .ok_or_else(ApiError::not_found)?;
    may_read(&p, row.floor_revision_id)?;
    Ok(Json(one_station(&mut conn, &p, row).await?))
}

#[derive(Debug, Clone, Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct UpdateStationBody {
    #[serde(default, skip_serializing_if = "Patch::is_absent")]
    #[schema(value_type = Option<String>)]
    pub name: Patch<String>,
    #[serde(default, skip_serializing_if = "Patch::is_absent")]
    #[schema(value_type = Option<i64>)]
    pub position: Patch<i64>,
    /// `null` clears.
    #[serde(default, skip_serializing_if = "Patch::is_absent")]
    #[schema(value_type = Option<String>)]
    pub title: Patch<String>,
    /// `null` clears.
    #[serde(default, skip_serializing_if = "Patch::is_absent")]
    #[schema(value_type = Option<String>)]
    pub job: Patch<String>,
    /// `null` clears.
    #[serde(default, skip_serializing_if = "Patch::is_absent")]
    #[schema(value_type = Option<String>)]
    pub prompt: Patch<String>,
    /// Replaces the whole list; `[]` removes every profile, `null` is refused.
    #[serde(default, skip_serializing_if = "Patch::is_absent")]
    #[schema(value_type = Option<Vec<ProfileDoc>>)]
    pub profiles: Patch<Vec<ProfileDoc>>,
    /// Replaces the whole list of Skill names; `[]` removes every Skill, `null` is refused.
    #[serde(default, skip_serializing_if = "Patch::is_absent")]
    #[schema(value_type = Option<Vec<String>>)]
    pub skills: Patch<Vec<String>>,
}

/// Change a Station of an unfrozen Revision.
#[utoipa::path(
    patch, path = "/stations/{id}", tag = "floors", operation_id = "updateStation",
    security(("bearer" = [])),
    params(("id" = String, Path, description = "Station id"),
           ("Idempotency-Key" = String, Header, description = IDEMPOTENCY_KEY_DOC)),
    request_body = UpdateStationBody,
    responses((status = 200, description = "The Station changed", body = StationOut), WriteErrors)
)]
pub async fn update_station(
    State(state): State<AppState>,
    Authed(p): Authed,
    key: IdempotencyKey,
    Path(id): Path<String>,
    Json(body): Json<UpdateStationBody>,
) -> Result<IdempotentReply, ApiError> {
    let id = path_id(&id)?;
    let principal = p.clone();
    let b = body.clone();
    write(
        &state,
        &p,
        key,
        "PATCH",
        &format!("/stations/{id}"),
        &body,
        move |conn| {
            let (principal, b) = (principal.clone(), b.clone());
            Box::pin(async move {
                let mut errors = Vec::new();
                let name = b.name.required("/name", "name").unwrap_or_else(|e| {
                    errors.push(e);
                    None
                });
                let position = b
                    .position
                    .required("/position", "position")
                    .unwrap_or_else(|e| {
                        errors.push(e);
                        None
                    });
                let profiles = b
                    .profiles
                    .clone()
                    .required("/profiles", "profiles")
                    .unwrap_or_else(|e| {
                        errors.push(e);
                        None
                    });
                let skills = b
                    .skills
                    .clone()
                    .required("/skills", "skills")
                    .unwrap_or_else(|e| {
                        errors.push(e);
                        None
                    });
                if !errors.is_empty() {
                    return Err(ApiError::invalid_field(errors));
                }
                let patch = StationPatch {
                    name,
                    position,
                    title: b.title.clone().nullable(),
                    job: b.job.clone().nullable(),
                    prompt: b.prompt.clone().nullable(),
                    profiles: profiles.map(|v| v.into_iter().map(Into::into).collect()),
                    skills,
                };
                let row = app::update_station(conn, &principal, id, &patch, now()).await?;
                reply(200, &one_station(conn, &principal, row).await?)
            })
        },
    )
    .await
}

/// Delete a Station of an unfrozen Revision.
///
/// Refused (409) while it has a Station Worker, for a Root Station whose group has other Stations, and when it is
/// the only Station of a group of a complete Default Revision (the group would lose its Root Station).
#[utoipa::path(
    delete, path = "/stations/{id}", tag = "floors", operation_id = "deleteStation",
    security(("bearer" = [])),
    params(("id" = String, Path, description = "Station id"),
           ("Idempotency-Key" = String, Header, description = IDEMPOTENCY_KEY_DOC)),
    responses((status = 204, description = "The Station is deleted"), WriteErrors)
)]
pub async fn delete_station(
    State(state): State<AppState>,
    Authed(p): Authed,
    key: IdempotencyKey,
    Path(id): Path<String>,
) -> Result<IdempotentReply, ApiError> {
    let id = path_id(&id)?;
    let principal = p.clone();
    write(
        &state,
        &p,
        key,
        "DELETE",
        &format!("/stations/{id}"),
        &(),
        move |conn| {
            let principal = principal.clone();
            Box::pin(async move {
                app::delete_station(conn, &principal, id, now()).await?;
                Ok(no_content())
            })
        },
    )
    .await
}

#[derive(Debug, Clone, Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct FloorHeartbeatBody {
    /// The runners that beat to floor-services since its last heartbeat. Empty when none did. Each line is read on
    /// its own: one Matara cannot use (not an object, a bad id, a run that is not an integer from 0 to 2^31 - 1)
    /// is skipped like any other ignored line, as are lines past the first 10,000.
    #[serde(default)]
    #[schema(value_type = Vec<RunnerHeardBody>)]
    pub runners: Vec<serde_json::Value>,
}

/// One line of a Floor's heartbeat.
#[derive(Debug, Clone, Deserialize, Serialize, ToSchema)]
pub struct RunnerHeardBody {
    /// The Work Item the runner runs.
    pub work_item_id: String,
    /// The `actual.run` the runner named (at least 0); left out while it does not know it, and then taken
    /// whatever the item's run.
    #[serde(default)]
    pub run: Option<i64>,
}

/// One line of a heartbeat as Matara can use it, or `None` to skip it.
fn heard_line(v: &serde_json::Value) -> Option<crate::app::responding::Heard> {
    let work_item_id = crate::domain::ids::parse_id(v.get("work_item_id")?.as_str()?)?;
    let run = match v.get("run") {
        None | Some(serde_json::Value::Null) => None,
        Some(r) => Some(i32::try_from(r.as_i64()?).ok().filter(|n| *n >= 0)?),
    };
    Some(crate::app::responding::Heard { work_item_id, run })
}

/// Say that a Floor's floor-services is alive, and which of its runners are.
///
/// By the Service Account granted the Floor to serve it (scope `stations:serve`), as itself, every 5 s while it
/// serves the Floor (ADR-0026). The body lists the runners that beat to it since its last heartbeat. Matara keeps
/// when it heard floor-services (`floor_services` of the Floor) and each listed runner (`heard` of its Work Item),
/// and writes no History. A listed line Matara cannot read, or of an item not of this Floor, finished, or naming a
/// run older than its `actual.run`, is ignored; the rest of the heartbeat still counts, and only a body that is
/// not a heartbeat at all is refused. Matara alone judges silence: while it has not heard floor-services for a
/// third of `MATARA_RUNNER_SILENT_AFTER` (20 s) it records the link down and judges none of the Floor's runners;
/// otherwise a runner it wants running and the infrastructure reports `running`, not heard for
/// `MATARA_RUNNER_SILENT_AFTER` (60 s; a new run, or a link just up, has twice as long), is found not responding and
/// a new run is asked for (`wanted.run`); 3 in a row hold the item (`held_not_responding`).
///
/// Takes no `Idempotency-Key` (rule R-IDEM): a heartbeat is a fact of now, and a repeat says it again.
#[utoipa::path(
    put, path = "/floors/{id}/heartbeat", tag = "floors", operation_id = "floorHeartbeat",
    security(("bearer" = [])),
    params(("id" = String, Path, description = "Floor id")),
    request_body = FloorHeartbeatBody,
    responses((status = 204, description = "Heard"), WriteErrors)
)]
pub async fn floor_heartbeat(
    State(state): State<AppState>,
    Authed(p): Authed,
    Path(id): Path<String>,
    Json(body): Json<FloorHeartbeatBody>,
) -> Result<axum::http::StatusCode, ApiError> {
    use crate::app::responding::{self as responding, RUNNERS_MAX};
    let id = path_id(&id)?;
    let runners: Vec<_> = body
        .runners
        .iter()
        .take(RUNNERS_MAX)
        .filter_map(heard_line)
        .collect();
    let mut conn = state.pool.acquire().await?;
    responding::floor_heartbeat(
        &mut conn,
        state.config.responding(),
        &p,
        id,
        &runners,
        now(),
    )
    .await?;
    Ok(axum::http::StatusCode::NO_CONTENT)
}
