use super::archive_check::Outcome;
use crate::{
    domain::{
        ids::Uuid,
        policy::{self, Action, Read},
        principal::{Actor, Principal},
    },
    http::problem::ApiError,
    store::{
        files::{self, FileRow},
        floors,
    },
};
use sqlx::PgConnection;
use time::OffsetDateTime;

async fn own_floor(conn: &mut PgConnection, p: &Principal) -> Result<Option<Uuid>, ApiError> {
    match p.actor {
        Actor::StationWorker {
            floor_revision_id, ..
        } => Ok(floors::floor_of_revision(conn, floor_revision_id).await?),
        _ => Ok(None),
    }
}

pub async fn upload_gate(
    conn: &mut PgConnection,
    p: &Principal,
    floor_id: Uuid,
) -> Result<(), ApiError> {
    if floors::get_floor(conn, floor_id).await?.is_none() {
        return Err(ApiError::not_found());
    }
    let own = own_floor(conn, p).await?;
    if matches!(p.actor, Actor::StationWorker { .. }) && own != Some(floor_id) {
        return Err(ApiError::not_found());
    }
    let action = Action::UploadFile {
        own_floor: own == Some(floor_id),
    };
    if policy::authorize(p, &action).is_allowed() {
        Ok(())
    } else {
        Err(ApiError::forbidden(
            "The credential does not allow uploading Files to this Floor.",
        ))
    }
}

#[derive(Clone, Copy)]
pub struct Upload<'a> {
    pub floor_id: Uuid,
    pub sha256: &'a str,
    pub size: i64,
    pub media_type: &'a str,
    pub check: &'a Outcome,
}

pub async fn record(
    conn: &mut PgConnection,
    p: &Principal,
    u: &Upload<'_>,
    now: OffsetDateTime,
) -> Result<(FileRow, bool), ApiError> {
    let Upload {
        floor_id,
        sha256,
        size,
        media_type,
        check,
    } = *u;
    upload_gate(conn, p, floor_id).await?;
    let by = p.actor_ref().ok_or_else(ApiError::internal)?;
    let created = files::insert(conn, floor_id, sha256, size, media_type, by, now).await?;
    let refusal = match check {
        Outcome::Passed => None,
        Outcome::Refused(r) => Some((r.code.as_str(), r.detail.as_str())),
    };
    files::set_skill_check(conn, floor_id, sha256, refusal).await?;
    let row = files::get(conn, floor_id, sha256)
        .await?
        .ok_or_else(ApiError::internal)?;
    Ok((row, created))
}

pub async fn readable(
    conn: &mut PgConnection,
    p: &Principal,
    floor_id: Uuid,
    sha256: &str,
) -> Result<FileRow, ApiError> {
    let row = files::get(conn, floor_id, sha256)
        .await?
        .ok_or_else(ApiError::not_found)?;
    let allowed =
        |referenced| policy::authorize(p, &Action::Read(Read::File { referenced })).is_allowed();
    if allowed(false) {
        return Ok(row);
    }
    if !allowed(true) {
        return Err(ApiError::forbidden(
            "The credential does not allow reading Files.",
        ));
    }
    if files::referenced_for(conn, p, floor_id, sha256).await? {
        Ok(row)
    } else {
        Err(ApiError::not_found())
    }
}
