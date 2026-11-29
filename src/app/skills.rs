use super::floors::{builder, lock_unfrozen, taken};
use crate::{
    domain::{
        error::{FieldCode, FieldError},
        file::{self, Sha256},
        ids::{Uuid, new_id},
        principal::Principal,
    },
    http::problem::ApiError,
    store::{files, floors, skills},
};
use sqlx::PgConnection;
use time::OffsetDateTime;

const ARCHIVE: &str = "/archive_sha256";

async fn checked_archive(
    conn: &mut PgConnection,
    floor_id: Uuid,
    sha: &Sha256,
) -> Result<(), ApiError> {
    let refuse = |code: FieldCode, detail: &str| {
        Err(ApiError::field(FieldError::new(ARCHIVE, code, detail)))
    };
    match files::skill_check(conn, floor_id, sha.as_str()).await? {
        None => refuse(
            FieldCode::InvalidReference,
            "no such File on this Floor: upload the archive first",
        ),
        Some((Some(state), _, _)) if state == "passed" => Ok(()),
        Some((Some(_), Some(code), Some(detail))) => refuse(
            FieldCode::ALL
                .into_iter()
                .find(|c| c.as_str() == code)
                .unwrap_or(FieldCode::InvalidFormat),
            &detail,
        ),
        Some(_) => refuse(
            FieldCode::InvalidFormat,
            "Matara has not read this File as an archive: upload it again",
        ),
    }
}

pub struct SkillIn<'a> {
    pub revision_id: Uuid,
    pub name: &'a str,
    pub archive_sha256: &'a str,
}

pub async fn create(
    conn: &mut PgConnection,
    p: &Principal,
    k: &SkillIn<'_>,
    now: OffsetDateTime,
) -> Result<Uuid, ApiError> {
    let by = builder(p)?;
    let mut errors = Vec::new();
    let key = file::skill_name("/name", k.name)
        .map_err(|e| errors.push(e))
        .ok();
    let sha = Sha256::field(ARCHIVE, "archive_sha256", k.archive_sha256)
        .map_err(|e| errors.push(e))
        .ok();
    let (Some(key), Some(sha)) = (key, sha) else {
        return Err(ApiError::invalid_field(errors));
    };
    let floor_id = floors::floor_of_revision(conn, k.revision_id)
        .await?
        .ok_or_else(|| {
            ApiError::field(FieldError::new(
                "/floor_revision_id",
                FieldCode::InvalidReference,
                "no such Floor Revision",
            ))
        })?;
    lock_unfrozen(conn, k.revision_id).await?;
    checked_archive(conn, floor_id, &sha).await?;
    let id = new_id();
    let row = skills::NewSkill {
        id,
        revision_id: k.revision_id,
        floor_id,
        name: key.as_str(),
        archive_sha256: sha.as_str(),
    };
    skills::insert(conn, &row, by, now)
        .await
        .map_err(taken("A Skill with this"))?;
    Ok(id)
}

pub async fn update(
    conn: &mut PgConnection,
    p: &Principal,
    id: Uuid,
    archive_sha256: &str,
    now: OffsetDateTime,
) -> Result<(), ApiError> {
    let by = builder(p)?;
    let sha = Sha256::field(ARCHIVE, "archive_sha256", archive_sha256).map_err(ApiError::field)?;
    let first = skills::get(conn, id)
        .await?
        .ok_or_else(ApiError::not_found)?;
    lock_unfrozen(conn, first.floor_revision_id).await?;
    let skill = skills::get(conn, id)
        .await?
        .ok_or_else(ApiError::not_found)?;
    if skill.archive_sha256 != sha.as_str() {
        checked_archive(conn, skill.floor_id, &sha).await?;
    }
    skills::set_archive(conn, id, sha.as_str(), by, now).await?;
    Ok(())
}

pub async fn delete(conn: &mut PgConnection, p: &Principal, id: Uuid) -> Result<(), ApiError> {
    builder(p)?;
    let first = skills::get(conn, id)
        .await?
        .ok_or_else(ApiError::not_found)?;
    lock_unfrozen(conn, first.floor_revision_id).await?;
    let skill = skills::get(conn, id)
        .await?
        .ok_or_else(ApiError::not_found)?;
    let users = skills::stations_using(conn, skill.floor_revision_id, &skill.name).await?;
    if !users.is_empty() {
        return Err(ApiError::invalid_state(format!(
            "The Skill is used by the Station(s) {}: remove it from them first.",
            users.join(", ")
        )));
    }
    skills::delete(conn, id).await?;
    Ok(())
}
