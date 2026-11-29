use super::common::{
    Filters, IDEMPOTENCY_KEY_DOC, PageParams, ReadErrors, WriteErrors, no_content, now, path_id,
    reply, write,
};
use crate::{
    app::skills::{self as app, SkillIn},
    domain::{
        ids::Uuid,
        policy::{self, Action, Read},
        principal::{Actor, Principal},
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
        page::Paged,
        skills::{self, SkillFilter, SkillRow},
    },
};
use axum::extract::{Path, State};
use serde::{Deserialize, Serialize};
use sqlx::PgConnection;
use utoipa::{IntoParams, ToSchema};
use utoipa_axum::{router::OpenApiRouter, routes};

pub fn router() -> OpenApiRouter<AppState> {
    OpenApiRouter::new()
        .routes(routes!(list_skills, create_skill))
        .routes(routes!(get_skill, update_skill, delete_skill))
}

#[derive(Debug, Serialize, ToSchema)]
pub struct SkillArchiveOut {
    /// Download with `GET /floors/{floor_id}/files/{sha256}/content`.
    pub sha256: String,
    pub size: i64,
    pub media_type: String,
}

#[derive(Debug, Serialize, ToSchema)]
pub struct SkillOut {
    pub id: String,
    /// Always `skill`.
    pub kind: &'static str,
    pub floor_revision_id: String,
    pub floor_id: String,
    pub name: String,
    /// The Skill's folder as one `.tar.gz` File: `SKILL.md` at the top, the rest under it, with file modes kept.
    pub archive: SkillArchiveOut,
    pub created_at: String,
    pub updated_at: String,
}

page_schema!(SkillPage, SkillOut);

fn out(r: SkillRow) -> SkillOut {
    SkillOut {
        id: r.id.to_string(),
        kind: "skill",
        floor_revision_id: r.floor_revision_id.to_string(),
        floor_id: r.floor_id.to_string(),
        name: r.name,
        archive: SkillArchiveOut {
            sha256: r.archive_sha256,
            size: r.archive_size,
            media_type: r.archive_media_type,
        },
        created_at: wire_time::format(r.created_at),
        updated_at: wire_time::format(r.updated_at),
    }
}

async fn one(conn: &mut PgConnection, id: Uuid) -> Result<SkillOut, ApiError> {
    let row = skills::get(conn, id)
        .await?
        .ok_or_else(ApiError::not_found)?;
    Ok(out(row))
}

fn worker_station(p: &Principal) -> Option<(Uuid, Uuid)> {
    match p.actor {
        Actor::StationWorker {
            station_id,
            floor_revision_id,
            ..
        } => Some((station_id, floor_revision_id)),
        _ => None,
    }
}

fn read_gate(p: &Principal) -> Result<(), ApiError> {
    let any = Action::Read(Read::Skill {
        used_by_own_station: true,
    });
    if policy::authorize(p, &any).is_allowed() {
        Ok(())
    } else {
        Err(ApiError::forbidden(
            "The credential does not allow reading Skills.",
        ))
    }
}

#[derive(IntoParams)]
#[into_params(parameter_in = Query)]
#[allow(dead_code)]
struct SkillFilterParams {
    floor_revision_id: Option<String>,
    name: Option<String>,
}

/// Skills.
///
/// Ordered by Revision id, name, then id. An admin or the Owner (scope `read`) lists every Skill; a Station Worker
/// lists only the Skills its own Station uses. Others are refused (403).
#[utoipa::path(
    get, path = "/skills", tag = "skills", operation_id = "listSkills",
    security(("bearer" = [])), params(PageParams, SkillFilterParams),
    responses((status = 200, description = "A page of Skills, ordered by floor_revision_id, name, id", body = SkillPage), ReadErrors)
)]
pub async fn list_skills(
    State(state): State<AppState>,
    Authed(p): Authed,
    page: Page,
    filters: Filters,
) -> Result<Json<Paged<SkillOut>>, ApiError> {
    read_gate(&p)?;
    let f = SkillFilter {
        floor_revision_id: filters.id("floor_revision_id")?,
        name: filters.text("name").map(str::to_owned),
        only_station: worker_station(&p).map(|(s, _)| s),
    };
    let mut conn = state.pool.acquire().await?;
    let rows = skills::list(&mut conn, &f, &page).await?;
    Ok(Json(Paged {
        data: rows.data.into_iter().map(out).collect(),
        next_cursor: rows.next_cursor,
    }))
}

#[derive(Debug, Clone, Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct CreateSkillBody {
    #[schema(value_type = String, format = "uuid")]
    pub floor_revision_id: Uuid,
    /// A key: `^[a-z][a-z0-9-]*$`, at most 64 characters; unique in the Revision.
    pub name: String,
    /// The sha256 of a `.tar.gz` File already uploaded to the Revision's Floor.
    pub archive_sha256: String,
}

/// Create a Skill in an unfrozen Revision.
///
/// The Skill is one `.tar.gz` File already uploaded to the Revision's Floor (`PUT /floors/{floor_id}/files/{sha256}`),
/// made with `tar -czf skill.tgz -C <folder> .`; an unknown sha256 is 422 `invalid_reference`. Matara reads the
/// archive while it is uploaded and refuses it here (422 on `/archive_sha256`) unless it is a valid tar.gz with a regular file `SKILL.md` at
/// its top, holding only files, directories, symlinks and hard links, whose paths and link targets stay inside the
/// folder and do not go through a symlink, with no path listed twice, at most 1,000 entries and at most
/// 33,554,432 bytes once decompressed. A fork copies every Skill, as references to the same Files.
#[utoipa::path(
    post, path = "/skills", tag = "skills", operation_id = "createSkill",
    security(("bearer" = [])),
    params(("Idempotency-Key" = String, Header, description = IDEMPOTENCY_KEY_DOC)),
    request_body = CreateSkillBody,
    responses((status = 201, description = "The Skill created", body = SkillOut), WriteErrors)
)]
pub async fn create_skill(
    State(state): State<AppState>,
    Authed(p): Authed,
    key: IdempotencyKey,
    Json(body): Json<CreateSkillBody>,
) -> Result<IdempotentReply, ApiError> {
    let principal = p.clone();
    let b = body.clone();
    write(&state, &p, key, "POST", "/skills", &body, move |conn| {
        let (principal, b) = (principal.clone(), b.clone());
        Box::pin(async move {
            let k = SkillIn {
                revision_id: b.floor_revision_id,
                name: &b.name,
                archive_sha256: &b.archive_sha256,
            };
            let id = app::create(conn, &principal, &k, now()).await?;
            reply(201, &one(conn, id).await?)
        })
    })
    .await
}

/// A Skill.
///
/// An admin or the Owner (scope `read`) reads every Skill; a Station Worker only one its own Station uses (another
/// is 404). Others are refused (403).
#[utoipa::path(
    get, path = "/skills/{id}", tag = "skills", operation_id = "getSkill",
    security(("bearer" = [])),
    params(("id" = String, Path, description = "Skill id")),
    responses((status = 200, description = "The Skill", body = SkillOut), ReadErrors)
)]
pub async fn get_skill(
    State(state): State<AppState>,
    Authed(p): Authed,
    Path(id): Path<String>,
) -> Result<Json<SkillOut>, ApiError> {
    let id = path_id(&id)?;
    read_gate(&p)?;
    let mut conn = state.pool.acquire().await?;
    let used = match worker_station(&p) {
        Some((station, _)) => skills::used_by_station(&mut conn, id, station).await?,
        None => false,
    };
    if !policy::authorize(
        &p,
        &Action::Read(Read::Skill {
            used_by_own_station: used,
        }),
    )
    .is_allowed()
    {
        return Err(ApiError::not_found());
    }
    Ok(Json(one(&mut conn, id).await?))
}

#[derive(Debug, Clone, Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct UpdateSkillBody {
    /// The sha256 of the new `.tar.gz` File; Matara checks it as on create.
    pub archive_sha256: String,
}

/// Replace the archive of a Skill of an unfrozen Revision.
#[utoipa::path(
    patch, path = "/skills/{id}", tag = "skills", operation_id = "updateSkill",
    security(("bearer" = [])),
    params(("id" = String, Path, description = "Skill id"),
           ("Idempotency-Key" = String, Header, description = IDEMPOTENCY_KEY_DOC)),
    request_body = UpdateSkillBody,
    responses((status = 200, description = "The Skill changed", body = SkillOut), WriteErrors)
)]
pub async fn update_skill(
    State(state): State<AppState>,
    Authed(p): Authed,
    key: IdempotencyKey,
    Path(id): Path<String>,
    Json(body): Json<UpdateSkillBody>,
) -> Result<IdempotentReply, ApiError> {
    let id = path_id(&id)?;
    let principal = p.clone();
    let archive = body.archive_sha256.clone();
    write(
        &state,
        &p,
        key,
        "PATCH",
        &format!("/skills/{id}"),
        &body,
        move |conn| {
            let (principal, archive) = (principal.clone(), archive.clone());
            Box::pin(async move {
                app::update(conn, &principal, id, &archive, now()).await?;
                reply(200, &one(conn, id).await?)
            })
        },
    )
    .await
}

/// Delete a Skill of an unfrozen Revision that no Station uses (else 409).
#[utoipa::path(
    delete, path = "/skills/{id}", tag = "skills", operation_id = "deleteSkill",
    security(("bearer" = [])),
    params(("id" = String, Path, description = "Skill id"),
           ("Idempotency-Key" = String, Header, description = IDEMPOTENCY_KEY_DOC)),
    responses((status = 204, description = "The Skill is deleted"), WriteErrors)
)]
pub async fn delete_skill(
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
        &format!("/skills/{id}"),
        &(),
        move |conn| {
            let principal = principal.clone();
            Box::pin(async move {
                app::delete(conn, &principal, id).await?;
                Ok(no_content())
            })
        },
    )
    .await
}
