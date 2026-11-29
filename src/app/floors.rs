//! Building Floors (SPEC §2.2, §5.3): Floors, forks, Station Groups, Stations and the Default Revision. Every
//! action here is `BuildFloors`. Locks follow ADR-0003: the Floor row, then Revision rows.

use crate::{
    app::tx::Locks,
    domain::{
        error::{Code, FieldCode, FieldError},
        file,
        floor::Tree,
        ids::{Uuid, new_id},
        policy::{self, Action},
        principal::{ActorRef, Principal},
        station::{self, Profile, StationConfig},
        text::{self, Key},
    },
    http::problem::ApiError,
    store::{
        accounts::{is_fk_violation, is_unique_violation},
        floors::{self, FloorRow, GroupRow, RevisionRow, StationChange, StationRow},
        skills,
    },
};
use sqlx::PgConnection;
use time::OffsetDateTime;

/// The caller's identity for the write, after the policy check.
pub(crate) fn builder(principal: &Principal) -> Result<ActorRef, ApiError> {
    if !policy::authorize(principal, &Action::BuildFloors).is_allowed() {
        return Err(ApiError::forbidden(
            "The credential does not allow building Floors.",
        ));
    }
    principal.actor_ref().ok_or_else(ApiError::internal)
}

pub(crate) fn taken(what: &str) -> impl Fn(sqlx::Error) -> ApiError + '_ {
    move |e| {
        if is_unique_violation(&e) {
            ApiError::conflict(format!("{what} name is taken."))
        } else {
            e.into()
        }
    }
}

fn invalid_ref(pointer: &str, detail: &str) -> ApiError {
    ApiError::field(FieldError::new(
        pointer,
        FieldCode::InvalidReference,
        detail,
    ))
}

fn position(pointer: &str, value: Option<i64>) -> Result<Option<i32>, FieldError> {
    match value {
        None => Ok(None),
        Some(p) if (0..=i64::from(i32::MAX)).contains(&p) => Ok(i32::try_from(p).ok()),
        Some(_) => Err(FieldError::out_of_range(
            pointer,
            "position must be 0 or more",
        )),
    }
}

/// The default name of a top group: the Floor name as a Key, else `top`.
pub fn slugify(name: &str) -> String {
    let mut out = String::new();
    for c in name.chars().flat_map(char::to_lowercase) {
        if c.is_ascii_lowercase() || c.is_ascii_digit() {
            out.push(c);
        } else if !out.ends_with('-') && !out.is_empty() {
            out.push('-');
        }
    }
    let out: String = out
        .trim_end_matches('-')
        .chars()
        .take(text::KEY_MAX)
        .collect();
    let out = out.trim_end_matches('-').to_owned();
    if out.starts_with(|c: char| c.is_ascii_lowercase()) {
        out
    } else {
        "top".to_owned()
    }
}

// ---------------------------------------------------------------- Floors

pub async fn create_floor(
    conn: &mut PgConnection,
    principal: &Principal,
    name: &str,
    top_group_name: Option<&str>,
    now: OffsetDateTime,
) -> Result<FloorRow, ApiError> {
    let by = builder(principal)?;
    let mut errors = Vec::new();
    if let Err(e) = text::required("/name", "name", name, text::NAME_MAX) {
        errors.push(e);
    }
    let top_name = match top_group_name {
        Some(n) => match Key::parse("/top_group_name", "top_group_name", n) {
            Ok(k) => k.as_str().to_owned(),
            Err(e) => {
                errors.push(e);
                String::new()
            }
        },
        None => slugify(name),
    };
    if !errors.is_empty() {
        return Err(ApiError::invalid_field(errors));
    }
    let (floor, rev, group) = (new_id(), new_id(), new_id());
    // circular references are deferred constraints, checked at commit
    floors::insert_floor(conn, floor, name, rev, by, now)
        .await
        .map_err(taken("A Floor with this"))?;
    floors::insert_revision(conn, rev, floor, 1, None, group, by, now).await?;
    floors::insert_group(conn, group, rev, &top_name, None, 0, by, now).await?;
    floors::get_floor(conn, floor)
        .await?
        .ok_or_else(ApiError::internal)
}

pub async fn update_floor(
    conn: &mut PgConnection,
    principal: &Principal,
    id: Uuid,
    name: Option<&str>,
    default_revision_id: Option<Uuid>,
    now: OffsetDateTime,
) -> Result<FloorRow, ApiError> {
    let by = builder(principal)?;
    if let Some(n) = name {
        text::required("/name", "name", n, text::NAME_MAX).map_err(ApiError::field)?;
    }
    if name.is_none() && default_revision_id.is_none() {
        return Err(ApiError::field(FieldError::new(
            "",
            FieldCode::Required,
            "at least one of name, default_revision_id is required",
        )));
    }
    let mut locks = Locks::new();
    if locks.floors(conn, &[id]).await? == 0 {
        return Err(ApiError::not_found());
    }
    if let Some(rev_id) = default_revision_id {
        locks.floor_revisions(conn, &[rev_id]).await?;
        let rev = floors::get_revision(conn, rev_id)
            .await?
            .filter(|r| r.floor_id == id)
            .ok_or_else(|| {
                invalid_ref("/default_revision_id", "not a Floor Revision of this Floor")
            })?;
        let tree = floors::load_tree(conn, rev.id, rev.top_group_id).await?;
        if !tree.is_complete() {
            let mut e = ApiError::new(
                Code::InvalidState,
                "A group of this Revision has no Root Station, so it cannot be the Default Revision.",
            );
            e.errors.push(FieldError::new(
                "/default_revision_id",
                FieldCode::InvalidReference,
                "the Revision has a group without a Root Station",
            ));
            return Err(e);
        }
    }
    floors::update_floor(conn, id, name, default_revision_id, by, now)
        .await
        .map_err(taken("A Floor with this"))?;
    floors::get_floor(conn, id)
        .await?
        .ok_or_else(ApiError::not_found)
}

// ---------------------------------------------------------------- Revisions

/// Fork a Revision (any, frozen or not) into a new unfrozen, non-Default Revision of the same Floor.
pub async fn fork(
    conn: &mut PgConnection,
    principal: &Principal,
    from_revision_id: Uuid,
    now: OffsetDateTime,
) -> Result<Uuid, ApiError> {
    let by = builder(principal)?;
    let floor_id = floors::floor_of_revision(conn, from_revision_id)
        .await?
        .ok_or_else(|| invalid_ref("/from_revision_id", "no such Floor Revision"))?;
    let mut locks = Locks::new();
    locks.floors(conn, &[floor_id]).await?;
    locks.floor_revisions(conn, &[from_revision_id]).await?;
    let from = floors::get_revision(conn, from_revision_id)
        .await?
        .ok_or_else(|| invalid_ref("/from_revision_id", "no such Floor Revision"))?;
    let tree = floors::load_tree(conn, from.id, from.top_group_id).await?;
    let copy = tree.fork(new_id);
    let id = new_id();
    let number = floors::next_revision_number(conn, floor_id).await?;
    floors::insert_revision(conn, id, floor_id, number, Some(from.id), copy.top, by, now).await?;
    floors::insert_tree(conn, id, &copy, by, now).await?;
    floors::set_settings(
        conn,
        id,
        Some(from.handoff_rounds),
        Some(&from.load_on_start),
        Some(&from.runtime),
        by,
        now,
    )
    .await?;
    skills::copy(conn, from.id, id, by, now, new_id).await?;
    Ok(id)
}

/// Change an unfrozen Revision's settings: `handoff_rounds` (0 up) and `load_on_start` (skill names, each a Key,
/// none twice; which skills exist is the runner's to find out) and `runtime` (an object keyed by component name,
/// stored and returned, never read by Matara).
pub async fn update_revision(
    conn: &mut PgConnection,
    principal: &Principal,
    id: Uuid,
    handoff_rounds: Option<i64>,
    load_on_start: Option<Vec<String>>,
    runtime: Option<serde_json::Value>,
    now: OffsetDateTime,
) -> Result<RevisionRow, ApiError> {
    let by = builder(principal)?;
    if handoff_rounds.is_none() && load_on_start.is_none() && runtime.is_none() {
        return Err(ApiError::field(FieldError::new(
            "",
            FieldCode::Required,
            "at least one of handoff_rounds, load_on_start, runtime is required",
        )));
    }
    let mut errors = Vec::new();
    let rounds = match handoff_rounds {
        None => None,
        Some(n) => match i32::try_from(n).ok().filter(|n| *n >= 0) {
            Some(n) => Some(n),
            None => {
                errors.push(FieldError::out_of_range(
                    "/handoff_rounds",
                    "handoff_rounds must be 0 or more",
                ));
                None
            }
        },
    };
    if let Some(names) = &load_on_start {
        file::check_load_on_start(names, &mut errors);
    }
    if let Some(r) = &runtime {
        crate::domain::floor::check_runtime(r, &mut errors);
    }
    if !errors.is_empty() {
        return Err(ApiError::invalid_field(errors));
    }
    lock_unfrozen(conn, id).await?;
    floors::set_settings(
        conn,
        id,
        rounds,
        load_on_start.as_deref(),
        runtime.as_ref(),
        by,
        now,
    )
    .await?;
    floors::get_revision(conn, id)
        .await?
        .ok_or_else(ApiError::not_found)
}

/// Lock a Revision for change and refuse when it is frozen (`409 revision_frozen`).
pub(crate) async fn lock_unfrozen(
    conn: &mut PgConnection,
    revision_id: Uuid,
) -> Result<(RevisionRow, Locks), ApiError> {
    let mut locks = Locks::new();
    locks.floor_revisions(conn, &[revision_id]).await?;
    let rev = floors::get_revision(conn, revision_id)
        .await?
        .ok_or_else(ApiError::not_found)?;
    if rev.frozen_at.is_some() {
        return Err(ApiError::new(
            Code::RevisionFrozen,
            "The Floor Revision is frozen: a Work Order was submitted to it.",
        ));
    }
    Ok((rev, locks))
}

/// A group of an unfrozen Revision, read again after the Revision lock was taken (what was read before it may be
/// gone or changed). A group that is gone is `404`.
async fn lock_group(
    conn: &mut PgConnection,
    id: Uuid,
) -> Result<(GroupRow, RevisionRow, Locks), ApiError> {
    let first = floors::get_group(conn, id)
        .await?
        .ok_or_else(ApiError::not_found)?;
    let (rev, locks) = lock_unfrozen(conn, first.floor_revision_id).await?;
    let group = floors::get_group(conn, id)
        .await?
        .ok_or_else(ApiError::not_found)?;
    Ok((group, rev, locks))
}

/// The same for a Station.
async fn lock_station(
    conn: &mut PgConnection,
    id: Uuid,
) -> Result<(StationRow, RevisionRow, Locks), ApiError> {
    let first = floors::get_station(conn, id)
        .await?
        .ok_or_else(ApiError::not_found)?;
    let (rev, locks) = lock_unfrozen(conn, first.floor_revision_id).await?;
    let station = floors::get_station(conn, id)
        .await?
        .ok_or_else(ApiError::not_found)?;
    Ok((station, rev, locks))
}

// ---------------------------------------------------------------- Station Groups

pub async fn create_group(
    conn: &mut PgConnection,
    principal: &Principal,
    name: &str,
    parent_group_id: Uuid,
    pos: Option<i64>,
    now: OffsetDateTime,
) -> Result<GroupRow, ApiError> {
    let by = builder(principal)?;
    let mut errors = Vec::new();
    let key = Key::parse("/name", "name", name)
        .map_err(|e| errors.push(e))
        .ok();
    let pos = position("/position", pos)
        .map_err(|e| errors.push(e))
        .ok()
        .flatten();
    if !errors.is_empty() {
        return Err(ApiError::invalid_field(errors));
    }
    let parent = floors::get_group(conn, parent_group_id)
        .await?
        .ok_or_else(|| invalid_ref("/parent_group_id", "no such Station Group"))?;
    lock_unfrozen(conn, parent.floor_revision_id).await?;
    // the parent may have been deleted while this waited for the lock
    if floors::get_group(conn, parent.id).await?.is_none() {
        return Err(invalid_ref("/parent_group_id", "no such Station Group"));
    }
    let id = new_id();
    let key = key.ok_or_else(ApiError::internal)?;
    floors::insert_group(
        conn,
        id,
        parent.floor_revision_id,
        key.as_str(),
        Some(parent.id),
        pos.unwrap_or(0),
        by,
        now,
    )
    .await
    .map_err(taken("A group with this"))?;
    floors::get_group(conn, id)
        .await?
        .ok_or_else(ApiError::internal)
}

#[derive(Debug, Clone, Default)]
pub struct GroupPatch {
    pub name: Option<String>,
    pub position: Option<i64>,
    pub root_station_id: Option<Uuid>,
}

pub async fn update_group(
    conn: &mut PgConnection,
    principal: &Principal,
    id: Uuid,
    patch: &GroupPatch,
    now: OffsetDateTime,
) -> Result<GroupRow, ApiError> {
    let by = builder(principal)?;
    let mut errors = Vec::new();
    let key = patch.name.as_deref().and_then(|n| {
        Key::parse("/name", "name", n)
            .map_err(|e| errors.push(e))
            .ok()
    });
    let pos = position("/position", patch.position)
        .map_err(|e| errors.push(e))
        .ok()
        .flatten();
    if patch.name.is_none() && patch.position.is_none() && patch.root_station_id.is_none() {
        errors.push(FieldError::new(
            "",
            FieldCode::Required,
            "at least one of name, position, root_station_id is required",
        ));
    }
    if !errors.is_empty() {
        return Err(ApiError::invalid_field(errors));
    }
    lock_group(conn, id).await?;
    if let Some(root) = patch.root_station_id {
        let ok = floors::get_station(conn, root)
            .await?
            .is_some_and(|s| s.group_id == id);
        if !ok {
            return Err(invalid_ref(
                "/root_station_id",
                "the Root Station must be a Station directly in this group",
            ));
        }
        floors::set_root(conn, id, Some(root), by, now).await?;
    }
    floors::update_group(conn, id, key.as_ref().map(Key::as_str), pos, by, now)
        .await
        .map_err(taken("A group with this"))?;
    floors::get_group(conn, id)
        .await?
        .ok_or_else(ApiError::not_found)
}

pub async fn delete_group(
    conn: &mut PgConnection,
    principal: &Principal,
    id: Uuid,
) -> Result<(), ApiError> {
    builder(principal)?;
    let (group, ..) = lock_group(conn, id).await?;
    if group.parent_group_id.is_none() {
        return Err(ApiError::conflict(
            "The top group of a Revision cannot be deleted.",
        ));
    }
    let (stations, groups) = floors::group_content_counts(conn, id).await?;
    if stations > 0 || groups > 0 {
        return Err(ApiError::conflict("The group is not empty."));
    }
    floors::delete_group(conn, id).await?;
    Ok(())
}

// ---------------------------------------------------------------- Stations

#[allow(clippy::too_many_arguments)]
pub async fn create_station(
    conn: &mut PgConnection,
    principal: &Principal,
    name: &str,
    group_id: Uuid,
    pos: Option<i64>,
    config: &StationConfig,
    now: OffsetDateTime,
) -> Result<StationRow, ApiError> {
    let by = builder(principal)?;
    let mut errors = Vec::new();
    let key = Key::parse("/name", "name", name)
        .map_err(|e| errors.push(e))
        .ok();
    station::check_texts(
        config.title.as_deref(),
        config.job.as_deref(),
        config.prompt.as_deref(),
        &mut errors,
    );
    station::check_profiles(&config.profiles, &mut errors);
    file::check_station_skills(&config.skills, &mut errors);
    let pos = position("/position", pos)
        .map_err(|e| errors.push(e))
        .ok()
        .flatten();
    if !errors.is_empty() {
        return Err(ApiError::invalid_field(errors));
    }
    let group = floors::get_group(conn, group_id)
        .await?
        .ok_or_else(|| invalid_ref("/group_id", "no such Station Group"))?;
    lock_unfrozen(conn, group.floor_revision_id).await?;
    let group = floors::get_group(conn, group_id)
        .await?
        .ok_or_else(|| invalid_ref("/group_id", "no such Station Group"))?;
    known_skills(conn, group.floor_revision_id, &config.skills).await?;
    let id = new_id();
    let key = key.ok_or_else(ApiError::internal)?;
    floors::insert_station(
        conn,
        id,
        group.id,
        group.floor_revision_id,
        key.as_str(),
        pos.unwrap_or(0),
        config,
        by,
        now,
    )
    .await
    .map_err(taken("A Station with this"))?;
    if group.root_station_id.is_none() {
        floors::set_root(conn, group.id, Some(id), by, now).await?;
    }
    floors::get_station(conn, id)
        .await?
        .ok_or_else(ApiError::internal)
}

#[derive(Debug, Clone, Default)]
pub struct StationPatch {
    pub name: Option<String>,
    pub position: Option<i64>,
    pub title: Option<Option<String>>,
    pub job: Option<Option<String>>,
    pub prompt: Option<Option<String>>,
    pub profiles: Option<Vec<Profile>>,
    pub skills: Option<Vec<String>>,
}

impl StationPatch {
    fn is_empty(&self) -> bool {
        self.name.is_none()
            && self.position.is_none()
            && self.title.is_none()
            && self.job.is_none()
            && self.prompt.is_none()
            && self.profiles.is_none()
            && self.skills.is_none()
    }
}

pub async fn update_station(
    conn: &mut PgConnection,
    principal: &Principal,
    id: Uuid,
    patch: &StationPatch,
    now: OffsetDateTime,
) -> Result<StationRow, ApiError> {
    let by = builder(principal)?;
    let mut errors = Vec::new();
    let key = patch.name.as_deref().and_then(|n| {
        Key::parse("/name", "name", n)
            .map_err(|e| errors.push(e))
            .ok()
    });
    let pos = position("/position", patch.position)
        .map_err(|e| errors.push(e))
        .ok()
        .flatten();
    station::check_texts(
        patch.title.as_ref().and_then(Option::as_deref),
        patch.job.as_ref().and_then(Option::as_deref),
        patch.prompt.as_ref().and_then(Option::as_deref),
        &mut errors,
    );
    if let Some(p) = &patch.profiles {
        station::check_profiles(p, &mut errors);
    }
    if let Some(s) = &patch.skills {
        file::check_station_skills(s, &mut errors);
    }
    if patch.is_empty() {
        errors.push(FieldError::new(
            "",
            FieldCode::Required,
            "at least one of name, position, title, job, prompt, profiles, skills is required",
        ));
    }
    if !errors.is_empty() {
        return Err(ApiError::invalid_field(errors));
    }
    let (station, _, _) = lock_station(conn, id).await?;
    if let Some(s) = &patch.skills {
        known_skills(conn, station.floor_revision_id, s).await?;
    }
    floors::update_station(
        conn,
        id,
        &StationChange {
            name: key.as_ref().map(Key::as_str),
            position: pos,
            title: patch.title.as_ref().map(Option::as_deref),
            job: patch.job.as_ref().map(Option::as_deref),
            prompt: patch.prompt.as_ref().map(Option::as_deref),
            profiles: patch.profiles.as_deref(),
            skills: patch.skills.as_deref(),
        },
        by,
        now,
    )
    .await
    .map_err(taken("A Station with this"))?;
    floors::get_station(conn, id)
        .await?
        .ok_or_else(ApiError::not_found)
}

pub async fn delete_station(
    conn: &mut PgConnection,
    principal: &Principal,
    id: Uuid,
    now: OffsetDateTime,
) -> Result<(), ApiError> {
    let by = builder(principal)?;
    // Revision, then the Station row (ADR-0003): creating a Station Worker locks the same row, so the count below
    // cannot change until this transaction ends
    let (station, rev, mut locks) = lock_station(conn, id).await?;
    locks.stations(conn, &[id]).await?;
    if floors::worker_count(conn, id).await? > 0 {
        return Err(ApiError::conflict(
            "The Station has a Station Worker and cannot be deleted.",
        ));
    }
    let (in_group, _) = floors::group_content_counts(conn, station.group_id).await?;
    if station.is_root {
        if in_group > 1 {
            return Err(ApiError::conflict(
                "The Station is the Root Station of its group, which has other Stations: make another Station the Root first.",
            ));
        }
        // the only Station: the group has no Root Station afterwards, which a complete Default Revision must not
        // come to have
        if rev.is_default
            && floors::load_tree(conn, rev.id, rev.top_group_id)
                .await?
                .is_complete()
        {
            return Err(ApiError::new(
                Code::InvalidState,
                "The Default Revision would be left with a group without a Root Station.",
            ));
        }
        floors::set_root(conn, station.group_id, None, by, now).await?;
    }
    // a Station Worker created meanwhile (it cannot be: the row is locked) is refused by the foreign key
    floors::delete_station(conn, id).await.map_err(|e| {
        if is_fk_violation(&e) {
            ApiError::conflict("The Station has a Station Worker and cannot be deleted.")
        } else {
            e.into()
        }
    })?;
    Ok(())
}

async fn known_skills(
    conn: &mut PgConnection,
    revision_id: Uuid,
    names: &[String],
) -> Result<(), ApiError> {
    if names.is_empty() {
        return Ok(());
    }
    let known = skills::names(conn, revision_id).await?;
    let errors: Vec<FieldError> = names
        .iter()
        .enumerate()
        .filter(|(_, n)| !known.contains(n))
        .map(|(i, _)| {
            FieldError::new(
                format!("/skills/{i}"),
                FieldCode::InvalidReference,
                "no such Skill in this Floor Revision",
            )
        })
        .collect();
    if errors.is_empty() {
        Ok(())
    } else {
        Err(ApiError::invalid_field(errors))
    }
}

/// The tree of a Revision, for the views.
pub async fn tree(conn: &mut PgConnection, rev: &RevisionRow) -> Result<Tree, ApiError> {
    Ok(floors::load_tree(conn, rev.id, rev.top_group_id).await?)
}
