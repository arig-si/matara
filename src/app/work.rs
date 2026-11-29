//! Work Orders and Work Items (SPEC §4, domain §3–§5): one function per action, each run inside the caller's
//! transaction (`app::idempotent` / `app::tx::run`). Order of refusals: not readable (404) → not allowed (403) →
//! invalid input (422) → locks → preconditions (409). Locks follow ADR-0003: every action on a Work Item locks the
//! root of its Work Order and nothing else of Work, then the History counter (taken inside
//! `store::history::append`, called once at the end through `app::run::append`, which also keeps `wanted` up to date).

use super::{run, tx::Locks};
use crate::{
    domain::{
        error::{FieldCode, FieldError},
        file::Sha256,
        ids::{Uuid, new_id},
        nano::Nano,
        policy::{self, Action, Read},
        principal::{Actor, Principal},
        run::wanted,
        station::resolve_profile,
        text,
        work::{self, BudgetError, State},
    },
    http::problem::ApiError,
    store::{
        files::{self, FileRow},
        floors,
        history::{self, EventActor, NewEvent},
        questions,
        work::{self as store, ItemRow, NewAttachment, NewItem, OrderFields},
    },
};
use serde_json::{Value, json};
use sqlx::PgConnection;
use time::{Date, OffsetDateTime};

// ---------------------------------------------------------------- helpers

#[derive(Debug, Clone)]
pub struct AttachmentIn {
    pub label: String,
    pub url: Option<String>,
    pub file_sha256: Option<String>,
}

async fn attachment_files(
    conn: &mut PgConnection,
    floor_id: Uuid,
    items: &[AttachmentIn],
) -> Result<Vec<Option<FileRow>>, ApiError> {
    let shas: Vec<String> = items.iter().filter_map(|a| a.file_sha256.clone()).collect();
    let found = files::existing(conn, floor_id, &shas).await?;
    let mut errors = Vec::new();
    let mut out = Vec::with_capacity(items.len());
    for (i, a) in items.iter().enumerate() {
        match &a.file_sha256 {
            None => out.push(None),
            Some(s) => match found.iter().find(|f| &f.sha256 == s) {
                Some(f) => out.push(Some(f.clone())),
                None => errors.push(FieldError::new(
                    format!("/attachments/{i}/file_sha256"),
                    FieldCode::InvalidReference,
                    "no such File on the Floor of this Work Order: upload it first",
                )),
            },
        }
    }
    if errors.is_empty() {
        Ok(out)
    } else {
        Err(ApiError::invalid_field(errors))
    }
}

fn new_attachments<'a>(
    items: &'a [AttachmentIn],
    found: &'a [Option<FileRow>],
) -> Vec<NewAttachment<'a>> {
    items
        .iter()
        .zip(found)
        .map(|(a, f)| NewAttachment {
            label: &a.label,
            url: a.url.as_deref(),
            file: f.as_ref().map(|f| (f.floor_id, f.sha256.as_str())),
        })
        .collect()
}

fn attachments_detail(items: &[AttachmentIn], found: &[Option<FileRow>]) -> Value {
    Value::Array(
        items
            .iter()
            .zip(found)
            .map(|(a, f)| {
                json!({
                    "label": a.label,
                    "url": a.url,
                    "file": f.as_ref().map(|f| json!({
                        "sha256": f.sha256, "size": f.size, "media_type": f.media_type,
                    })),
                })
            })
            .collect(),
    )
}

fn forbidden(what: &str) -> ApiError {
    ApiError::forbidden(format!("The credential does not allow {what}."))
}

fn allow(p: &Principal, a: &Action, what: &str) -> Result<(), ApiError> {
    if policy::authorize(p, a).is_allowed() {
        Ok(())
    } else {
        Err(forbidden(what))
    }
}

/// `409 invalid_state`, naming the field to blame when there is one.
fn invalid_state(detail: &str, pointer: Option<String>) -> ApiError {
    let mut e = ApiError::invalid_state(detail);
    if let Some(p) = pointer {
        e.errors
            .push(FieldError::new(p, FieldCode::NotAllowed, detail));
    }
    e
}

fn invalid_ref(pointer: String, detail: &str) -> ApiError {
    ApiError::field(FieldError::new(
        pointer,
        FieldCode::InvalidReference,
        detail,
    ))
}

/// `409 invalid_state` for a write that a finished item (`accepted` or `cancelled`) refuses.
pub(crate) fn finished(row: &ItemRow) -> Result<(), ApiError> {
    match State::parse(&row.state) {
        Some(State::Accepted) => Err(ApiError::invalid_state("The Work Item is accepted.")),
        Some(State::Cancelled) => Err(ApiError::invalid_state("The Work Item is cancelled.")),
        _ => Ok(()),
    }
}

fn state_of(row: &ItemRow) -> Result<State, ApiError> {
    State::parse(&row.state).ok_or_else(ApiError::internal)
}

fn nano_s(n: i64) -> Value {
    json!(Nano(n).to_string())
}

fn collect(errors: &mut Vec<FieldError>, r: Result<(), FieldError>) {
    if let Err(e) = r {
        errors.push(e);
    }
}

fn check_attachments(errors: &mut Vec<FieldError>, items: &[AttachmentIn]) {
    if items.len() > text::MAX_ATTACHMENTS_PER_CALL {
        errors.push(FieldError::new(
            "/attachments",
            FieldCode::OutOfRange,
            format!(
                "at most {} attachments per call",
                text::MAX_ATTACHMENTS_PER_CALL
            ),
        ));
        return;
    }
    for (i, a) in items.iter().enumerate() {
        collect(
            errors,
            text::required(
                &format!("/attachments/{i}/label"),
                "label",
                &a.label,
                text::NAME_MAX,
            ),
        );
        match (&a.url, &a.file_sha256) {
            (Some(url), None) => collect(
                errors,
                text::http_url(&format!("/attachments/{i}/url"), "url", url),
            ),
            (None, Some(sha)) => collect(
                errors,
                Sha256::field(&format!("/attachments/{i}/file_sha256"), "file_sha256", sha)
                    .map(|_| ()),
            ),
            _ => errors.push(FieldError::new(
                format!("/attachments/{i}"),
                FieldCode::Required,
                "an Attachment has exactly one of url and file_sha256",
            )),
        }
    }
}

/// The name and identity recorded in History for `principal`.
pub(crate) async fn event_actor(
    conn: &mut PgConnection,
    p: &Principal,
) -> Result<EventActor, ApiError> {
    Ok(match &p.actor {
        Actor::User { id, .. } => EventActor::User {
            id: *id,
            name: store::user_name(conn, *id)
                .await?
                .ok_or_else(ApiError::internal)?,
        },
        Actor::ServiceAccount { id, .. } => EventActor::ServiceAccount {
            id: *id,
            name: store::service_account_name(conn, *id)
                .await?
                .ok_or_else(ApiError::internal)?,
        },
        Actor::StationWorker {
            service_account_id,
            station_id,
            ..
        } => EventActor::StationWorker {
            service_account_id: *service_account_id,
            station_id: *station_id,
            station_name: store::station_info(conn, *station_id)
                .await?
                .ok_or_else(ApiError::internal)?
                .name,
        },
        Actor::System => EventActor::System,
    })
}

pub(crate) fn ev(
    at: OffsetDateTime,
    kind: &'static str,
    actor: &EventActor,
    item: &ItemRow,
) -> NewEvent {
    NewEvent {
        at,
        kind,
        actor: actor.clone(),
        work_order_id: item.work_order_id,
        work_item_id: item.id,
        target_station_id: None,
        target_floor_revision_id: None,
        from_state: None,
        to_state: None,
        attempt: item.attempt,
        detail: json!({}),
    }
}

pub(crate) fn question_event(
    at: OffsetDateTime,
    kind: &'static str,
    actor: &EventActor,
    item: &ItemRow,
) -> NewEvent {
    ev(at, kind, actor, item)
}

async fn reload(conn: &mut PgConnection, id: Uuid) -> Result<ItemRow, ApiError> {
    store::get_item(conn, id)
        .await?
        .ok_or_else(ApiError::internal)
}

/// T7 for the item and each ancestor, leaf to root (SPEC §4); the caller holds the Work Order lock.
async fn pause_check(
    conn: &mut PgConnection,
    path: &[Uuid],
    at: OffsetDateTime,
    wo: Uuid,
    events: &mut Vec<NewEvent>,
) -> Result<(), ApiError> {
    for r in store::path_rows(conn, path).await?.iter().rev() {
        let st = State::parse(&r.state).ok_or_else(ApiError::internal)?;
        if work::should_pause(st, r.spent_nano, r.budget_nano) {
            store::set_state(conn, r.id, "paused", at).await?;
            events.push(NewEvent {
                at,
                kind: "paused",
                actor: EventActor::System,
                work_order_id: wo,
                work_item_id: r.id,
                target_station_id: None,
                target_floor_revision_id: None,
                from_state: Some("in_work"),
                to_state: Some("paused"),
                attempt: r.attempt,
                detail: json!({"spent_nano": nano_s(r.spent_nano), "budget_nano": nano_s(r.budget_nano)}),
            });
        }
    }
    Ok(())
}

/// T8 for one item.
async fn resume_check(
    conn: &mut PgConnection,
    id: Uuid,
    wo: Uuid,
    at: OffsetDateTime,
    events: &mut Vec<NewEvent>,
) -> Result<(), ApiError> {
    let row = reload(conn, id).await?;
    if work::should_resume(state_of(&row)?, row.spent_nano, row.budget_nano) {
        store::set_state(conn, id, "in_work", at).await?;
        events.push(NewEvent {
            at,
            kind: "resumed",
            actor: EventActor::System,
            work_order_id: wo,
            work_item_id: id,
            target_station_id: None,
            target_floor_revision_id: None,
            from_state: Some("paused"),
            to_state: Some("in_work"),
            attempt: row.attempt,
            detail: json!({"spent_nano": nano_s(row.spent_nano), "budget_nano": nano_s(row.budget_nano)}),
        });
    }
    Ok(())
}

pub(crate) async fn visible(
    conn: &mut PgConnection,
    p: &Principal,
    id: Uuid,
) -> Result<ItemRow, ApiError> {
    store::get_visible(conn, p, id)
        .await?
        .ok_or_else(ApiError::not_found)
}

fn parse_due(s: &str) -> Result<Date, FieldError> {
    let fmt = time::macros::format_description!("[year]-[month]-[day]");
    Date::parse(s, &fmt)
        .ok()
        .filter(|d| d.format(&fmt).is_ok_and(|f| f == s))
        .ok_or_else(|| FieldError::invalid_format("/due_on", "due_on must be a date YYYY-MM-DD"))
}

fn due_s(d: Option<Date>) -> Value {
    d.map_or(Value::Null, |d| {
        let fmt = time::macros::format_description!("[year]-[month]-[day]");
        json!(d.format(&fmt).unwrap_or_default())
    })
}

fn opt_id(v: Option<Uuid>) -> Value {
    v.map_or(Value::Null, |u| json!(u.to_string()))
}

// ---------------------------------------------------------------- T1 submit

#[derive(Debug, Clone)]
pub struct SubmitIn {
    pub floor_id: Uuid,
    pub floor_revision_id: Option<Uuid>,
    pub title: String,
    pub request: String,
    pub acceptance: Option<String>,
    pub budget_nano: i64,
    pub customer_id: Option<Uuid>,
    pub outcome_id: Option<Uuid>,
    pub due_on: Option<String>,
    pub profile: Option<String>,
    pub attachments: Vec<AttachmentIn>,
}

fn opt_s(v: &Option<String>) -> Value {
    v.as_ref().map_or(Value::Null, |s| json!(s))
}

pub async fn submit_work_order(
    conn: &mut PgConnection,
    p: &Principal,
    i: &SubmitIn,
    at: OffsetDateTime,
) -> Result<ItemRow, ApiError> {
    allow(p, &Action::SubmitWorkOrder, "submitting Work Orders")?;
    let by = p.actor_ref().ok_or_else(ApiError::internal)?;
    let mut errors = Vec::new();
    collect(
        &mut errors,
        text::required("/title", "title", &i.title, text::TITLE_MAX),
    );
    collect(
        &mut errors,
        text::required("/request", "request", &i.request, text::LONG_TEXT_MAX),
    );
    if let Some(a) = &i.acceptance {
        collect(
            &mut errors,
            text::optional("/acceptance", "acceptance", a, text::LONG_TEXT_MAX),
        );
    }
    if i.budget_nano <= 0 {
        errors.push(FieldError::out_of_range(
            "/budget_nano",
            "budget_nano must be greater than 0",
        ));
    }
    // A Work Order a Service Account submits names the User who is its customer.
    if matches!(p.actor, Actor::ServiceAccount { .. }) && i.customer_id.is_none() {
        errors.push(FieldError::new(
            "/customer_id",
            FieldCode::Required,
            "customer_id is required when a Service Account submits",
        ));
    }
    let due = match i.due_on.as_deref().map(parse_due) {
        Some(Ok(d)) => Some(d),
        Some(Err(e)) => {
            errors.push(e);
            None
        }
        None => None,
    };
    check_attachments(&mut errors, &i.attachments);
    if !errors.is_empty() {
        return Err(ApiError::invalid_field(errors));
    }
    if let Some(u) = i.customer_id
        && !store::user_exists(conn, u).await?
    {
        return Err(invalid_ref("/customer_id".into(), "no such User"));
    }
    if let Some(o) = i.outcome_id
        && !store::outcome_exists(conn, o).await?
    {
        return Err(invalid_ref("/outcome_id".into(), "no such Outcome"));
    }
    let actor = event_actor(conn, p).await?;

    let mut locks = Locks::new();
    if locks.floors(conn, &[i.floor_id]).await? == 0 {
        return Err(invalid_ref("/floor_id".into(), "no such Floor"));
    }
    let floor = floors::get_floor(conn, i.floor_id)
        .await?
        .ok_or_else(ApiError::internal)?;
    let rev_id = i.floor_revision_id.unwrap_or(floor.default_revision_id);
    if locks.floor_revisions(conn, &[rev_id]).await? == 0 {
        return Err(invalid_ref(
            "/floor_revision_id".into(),
            "no such Floor Revision",
        ));
    }
    let rev = floors::get_revision(conn, rev_id)
        .await?
        .filter(|r| r.floor_id == i.floor_id)
        .ok_or_else(|| invalid_ref("/floor_revision_id".into(), "not a Revision of this Floor"))?;
    let tree = floors::load_tree(conn, rev.id, rev.top_group_id).await?;
    if !tree.is_complete() {
        return Err(invalid_state(
            "A group of this Floor Revision has no Root Station, so Work Orders cannot be submitted to it.",
            Some("/floor_revision_id".into()),
        ));
    }
    let root_station = tree
        .groups
        .iter()
        .find(|g| g.id == tree.top)
        .and_then(|g| g.root_station)
        .ok_or_else(|| {
            invalid_state(
                "The top group of this Floor Revision has no Root Station.",
                Some("/floor_revision_id".into()),
            )
        })?;
    let profile = resolve_profile(
        &store::station_profiles(conn, root_station).await?,
        i.profile.as_deref(),
        "/profile",
    )
    .map_err(ApiError::field)?;
    let att_files = attachment_files(conn, i.floor_id, &i.attachments).await?;
    let state = State::InHandoff.as_str();
    floors::freeze(conn, rev.id, at).await?;

    let id = new_id();
    store::insert_item(
        conn,
        &NewItem {
            id,
            work_order_id: id,
            parent_id: None,
            depth: 0,
            path: &[id],
            title: &i.title,
            request: &i.request,
            acceptance: i.acceptance.as_deref(),
            customer_station_id: None,
            supplying_station_id: root_station,
            budget_nano: i.budget_nano,
            state,
            floor_id: Some(i.floor_id),
            floor_revision_id: Some(rev.id),
            submitted_by: Some(by),
            customer_user_id: i.customer_id,
            outcome_id: i.outcome_id,
            due_on: due,
            created_by_service_account_id: None,
            profile: profile.as_deref(),
            wanted: wanted(State::InHandoff, false, None).0,
            at,
        },
    )
    .await?;
    let atts = new_attachments(&i.attachments, &att_files);
    let att_ids: Vec<Uuid> = atts.iter().map(|_| new_id()).collect();
    store::insert_attachments(conn, id, "create", 1, &atts, &att_ids, at).await?;
    let row = reload(conn, id).await?;
    let mut e = ev(at, "submitted", &actor, &row);
    e.target_floor_revision_id = Some(rev.id);
    e.target_station_id = Some(root_station);
    e.to_state = Some(state);
    e.detail = json!({
        "budget_nano": nano_s(i.budget_nano), "outcome_id": opt_id(i.outcome_id),
        "due_on": due_s(due), "customer_id": opt_id(i.customer_id), "profile": opt_s(&profile),
        "attachment_count": i.attachments.len(),
        "attachments": attachments_detail(&i.attachments, &att_files),
    });
    run::append(conn, &mut locks, &[e]).await?;
    Ok(row)
}

// ---------------------------------------------------------------- T2 create child

#[derive(Debug, Clone)]
pub struct CreateChildIn {
    pub parent_id: Uuid,
    pub supplying_station_id: Uuid,
    pub title: String,
    pub request: String,
    pub acceptance: Option<String>,
    pub budget_nano: i64,
    pub verifies_ids: Vec<Uuid>,
    pub attachments: Vec<AttachmentIn>,
    pub profile: Option<String>,
}

pub async fn create_child(
    conn: &mut PgConnection,
    p: &Principal,
    i: &CreateChildIn,
    at: OffsetDateTime,
) -> Result<ItemRow, ApiError> {
    let parent = store::get_visible(conn, p, i.parent_id)
        .await?
        .ok_or_else(|| invalid_ref("/parent_id".into(), "no such Work Item"))?;
    allow(
        p,
        &Action::CreateChild {
            parent_supplier: parent.supplying_station_id,
        },
        "creating Work Items for this parent",
    )?;
    let mut errors = Vec::new();
    collect(
        &mut errors,
        text::required("/title", "title", &i.title, text::TITLE_MAX),
    );
    collect(
        &mut errors,
        text::required("/request", "request", &i.request, text::LONG_TEXT_MAX),
    );
    if let Some(a) = &i.acceptance {
        collect(
            &mut errors,
            text::optional("/acceptance", "acceptance", a, text::LONG_TEXT_MAX),
        );
    }
    if i.budget_nano <= 0 {
        errors.push(FieldError::out_of_range(
            "/budget_nano",
            "budget_nano must be greater than 0",
        ));
    }
    check_attachments(&mut errors, &i.attachments);
    if !errors.is_empty() {
        return Err(ApiError::invalid_field(errors));
    }
    if store::station_info(conn, i.supplying_station_id)
        .await?
        .is_none()
    {
        return Err(invalid_ref(
            "/supplying_station_id".into(),
            "no such Station",
        ));
    }
    let mut verified = i.verifies_ids.clone();
    verified.sort_unstable();
    verified.dedup();
    let found = store::visible_items(conn, p, &verified).await?;
    for (idx, v) in i.verifies_ids.iter().enumerate() {
        if !found.iter().any(|f| f.id == *v) {
            return Err(invalid_ref(
                format!("/verifies_ids/{idx}"),
                "no such Work Item",
            ));
        }
    }
    let actor = event_actor(conn, p).await?;

    let mut locks = Locks::new();
    locks.work_orders(conn, &[parent.work_order_id]).await?;
    let parent = reload(conn, parent.id).await?;
    if !state_of(&parent)?.may_create_children() {
        return Err(invalid_state(
            "The parent Work Item is not in_handoff, pushed_back or in_work.",
            Some("/parent_id".into()),
        ));
    }
    let root = reload(conn, parent.work_order_id).await?;
    let att_files = attachment_files(
        conn,
        root.floor_id.ok_or_else(ApiError::internal)?,
        &i.attachments,
    )
    .await?;
    let rev = root.floor_revision_id.ok_or_else(ApiError::internal)?;
    let top = floors::get_revision(conn, rev)
        .await?
        .ok_or_else(ApiError::internal)?
        .top_group_id;
    let tree = floors::load_tree(conn, rev, top).await?;
    if !tree
        .sends_to(parent.supplying_station_id)
        .contains(&i.supplying_station_id)
    {
        return Err(invalid_state(
            "The parent's supplying Station does not Send To this Station.",
            Some("/supplying_station_id".into()),
        ));
    }
    for (idx, v) in i.verifies_ids.iter().enumerate() {
        let f = found
            .iter()
            .find(|f| f.id == *v)
            .ok_or_else(ApiError::internal)?;
        if f.work_order_id != parent.work_order_id
            || f.customer_station_id != Some(parent.supplying_station_id)
        {
            return Err(invalid_state(
                "A verified Work Item must belong to the same Work Order and have been requested by the creating Station.",
                Some(format!("/verifies_ids/{idx}")),
            ));
        }
    }
    let profile = resolve_profile(
        &store::station_profiles(conn, i.supplying_station_id).await?,
        i.profile.as_deref(),
        "/profile",
    )
    .map_err(ApiError::field)?;
    let state = State::InHandoff.as_str();

    let id = new_id();
    let mut path = parent.path.clone();
    path.push(id);
    let worker_sa = match &p.actor {
        Actor::StationWorker {
            service_account_id, ..
        } => Some(*service_account_id),
        _ => None,
    };
    store::insert_item(
        conn,
        &NewItem {
            id,
            work_order_id: parent.work_order_id,
            parent_id: Some(parent.id),
            depth: parent.depth + 1,
            path: &path,
            title: &i.title,
            request: &i.request,
            acceptance: i.acceptance.as_deref(),
            customer_station_id: Some(parent.supplying_station_id),
            supplying_station_id: i.supplying_station_id,
            budget_nano: i.budget_nano,
            state,
            floor_id: None,
            floor_revision_id: None,
            submitted_by: None,
            customer_user_id: None,
            outcome_id: None,
            due_on: None,
            created_by_service_account_id: worker_sa,
            profile: profile.as_deref(),
            wanted: wanted(State::InHandoff, false, None).0,
            at,
        },
    )
    .await?;
    store::insert_verifies(conn, id, &verified).await?;
    let atts = new_attachments(&i.attachments, &att_files);
    let att_ids: Vec<Uuid> = atts.iter().map(|_| new_id()).collect();
    store::insert_attachments(conn, id, "create", 1, &atts, &att_ids, at).await?;
    let row = reload(conn, id).await?;
    let mut e = ev(at, "created", &actor, &row);
    e.target_station_id = Some(i.supplying_station_id);
    e.to_state = Some(state);
    e.detail = json!({
        "parent_title": parent.title, "budget_nano": nano_s(i.budget_nano),
        "verifies_ids": verified.iter().map(Uuid::to_string).collect::<Vec<_>>(),
        "attachment_count": i.attachments.len(), "profile": opt_s(&profile),
        "attachments": attachments_detail(&i.attachments, &att_files),
    });
    run::append(conn, &mut locks, &[e]).await?;
    Ok(row)
}

// ---------------------------------------------------------------- T4 return

pub async fn return_item(
    conn: &mut PgConnection,
    p: &Principal,
    id: Uuid,
    result: &str,
    attachments: &[AttachmentIn],
    at: OffsetDateTime,
) -> Result<ItemRow, ApiError> {
    let item = visible(conn, p, id).await?;
    allow(
        p,
        &Action::Return {
            supplier: item.supplying_station_id,
        },
        "returning this Work Item",
    )?;
    let mut errors = Vec::new();
    collect(
        &mut errors,
        text::required("/result", "result", result, text::LONG_TEXT_MAX),
    );
    check_attachments(&mut errors, attachments);
    if !errors.is_empty() {
        return Err(ApiError::invalid_field(errors));
    }
    let actor = event_actor(conn, p).await?;
    let mut locks = Locks::new();
    locks.work_orders(conn, &[item.work_order_id]).await?;

    let item = reload(conn, id).await?;
    if state_of(&item)? != State::InWork {
        return Err(invalid_state("The Work Item is not in_work.", None));
    }
    let floor_id = reload(conn, item.work_order_id)
        .await?
        .floor_id
        .ok_or_else(ApiError::internal)?;
    let found = attachment_files(conn, floor_id, attachments).await?;
    store::set_returned(conn, id, result, at).await?;
    let atts = new_attachments(attachments, &found);
    let att_ids: Vec<Uuid> = atts.iter().map(|_| new_id()).collect();
    store::insert_attachments(conn, id, "return", item.attempt, &atts, &att_ids, at).await?;
    let mut e = ev(at, "returned", &actor, &item);
    e.target_station_id = item.customer_station_id;
    e.from_state = Some("in_work");
    e.to_state = Some("in_review");
    e.detail = json!({
        "result": result, "attachment_count": attachments.len(),
        "attachments": attachments_detail(attachments, &found),
    });
    run::append(conn, &mut locks, &[e]).await?;
    reload(conn, id).await
}

// ---------------------------------------------------------------- Handoff

/// Commit to an item in handoff: it is `in_work`.
pub async fn commit(
    conn: &mut PgConnection,
    p: &Principal,
    id: Uuid,
    understanding: &str,
    at: OffsetDateTime,
) -> Result<ItemRow, ApiError> {
    let item = visible(conn, p, id).await?;
    allow(
        p,
        &Action::Commit {
            supplier: item.supplying_station_id,
        },
        "committing to this Work Item",
    )?;
    text::required(
        "/understanding",
        "understanding",
        understanding,
        text::LONG_TEXT_MAX,
    )
    .map_err(ApiError::field)?;
    let actor = event_actor(conn, p).await?;
    let mut locks = Locks::new();
    locks.work_orders(conn, &[item.work_order_id]).await?;

    let item = reload(conn, id).await?;
    if state_of(&item)? != State::InHandoff {
        return Err(invalid_state("The Work Item is not in_handoff.", None));
    }
    store::set_committed(conn, id, "in_work", understanding, at).await?;
    let mut e = ev(at, "committed", &actor, &item);
    e.target_station_id = item.customer_station_id;
    e.from_state = Some("in_handoff");
    e.to_state = Some("in_work");
    e.detail = json!({"understanding": understanding});
    let mut events = vec![e];
    pause_check(conn, &[id], at, item.work_order_id, &mut events).await?;
    run::append(conn, &mut locks, &events).await?;
    reload(conn, id).await
}

/// Push back on an item in handoff, while rounds of push back are left; its customer replies with `amend`.
pub async fn push_back(
    conn: &mut PgConnection,
    p: &Principal,
    id: Uuid,
    reasons: &str,
    at: OffsetDateTime,
) -> Result<ItemRow, ApiError> {
    let item = visible(conn, p, id).await?;
    allow(
        p,
        &Action::PushBack {
            supplier: item.supplying_station_id,
        },
        "pushing back on this Work Item",
    )?;
    text::required("/reasons", "reasons", reasons, text::LONG_TEXT_MAX).map_err(ApiError::field)?;
    let actor = event_actor(conn, p).await?;
    let mut locks = Locks::new();
    locks.work_orders(conn, &[item.work_order_id]).await?;
    let item = reload(conn, id).await?;
    if state_of(&item)? != State::InHandoff {
        return Err(invalid_state("The Work Item is not in_handoff.", None));
    }
    let rounds = item.handoff_rounds;
    if !work::may_push_back(item.push_back_round, rounds) {
        return Err(invalid_state(
            &format!("All {rounds} rounds of push back on this Work Item are used: commit to it."),
            None,
        ));
    }
    store::set_pushed_back(conn, id, at).await?;
    let mut e = ev(at, "pushed_back", &actor, &item);
    e.target_station_id = item.customer_station_id;
    e.from_state = Some("in_handoff");
    e.to_state = Some("pushed_back");
    e.detail = json!({"reasons": reasons, "round": item.push_back_round + 1, "rounds": rounds});
    run::append(conn, &mut locks, &[e]).await?;
    reload(conn, id).await
}

#[derive(Debug, Clone)]
pub struct AmendIn {
    pub reply: String,
    pub title: Option<String>,
    pub request: Option<String>,
    pub acceptance: Option<String>,
}

/// Amend an item, or keep it as it is, with a reply. To a push back it is the reply: back to `in_handoff`. After
/// commit it goes back to `in_handoff` with fresh rounds of push back.
pub async fn amend(
    conn: &mut PgConnection,
    p: &Principal,
    id: Uuid,
    i: &AmendIn,
    at: OffsetDateTime,
) -> Result<ItemRow, ApiError> {
    let item = visible(conn, p, id).await?;
    allow(
        p,
        &Action::Amend {
            customer_station: item.customer_station_id,
        },
        "amending this Work Item",
    )?;
    let mut errors = Vec::new();
    collect(
        &mut errors,
        text::required("/reply", "reply", &i.reply, text::LONG_TEXT_MAX),
    );
    if let Some(t) = &i.title {
        collect(
            &mut errors,
            text::required("/title", "title", t, text::TITLE_MAX),
        );
    }
    if let Some(r) = &i.request {
        collect(
            &mut errors,
            text::required("/request", "request", r, text::LONG_TEXT_MAX),
        );
    }
    if let Some(a) = &i.acceptance {
        collect(
            &mut errors,
            text::optional("/acceptance", "acceptance", a, text::LONG_TEXT_MAX),
        );
    }
    if !errors.is_empty() {
        return Err(ApiError::invalid_field(errors));
    }
    let actor = event_actor(conn, p).await?;
    let supplier = item.supplying_station_id;
    let mut locks = Locks::new();
    locks.work_orders(conn, &[item.work_order_id]).await?;

    let item = reload(conn, id).await?;
    let from = state_of(&item)?;
    if !from.amendable() {
        return Err(invalid_state(
            if from == State::InHandoff {
                "The Work Item is in_handoff and has no push back waiting for a reply."
            } else {
                "The Work Item can be amended only while pushed_back, in_work or paused."
            },
            None,
        ));
    }
    let to = State::InHandoff;
    let reset = from != State::PushedBack;
    let mut changes = serde_json::Map::new();
    let mut change = |field: &str, old: Option<&str>, new: &Option<String>| -> Option<String> {
        let n = new.as_deref()?;
        if old == Some(n) || (old.is_none() && n.is_empty()) {
            return None;
        }
        changes.insert(field.to_owned(), json!({"old": old, "new": n}));
        Some(n.to_owned())
    };
    let title = change("title", Some(&item.title), &i.title);
    let request = change("request", Some(&item.request), &i.request);
    let acceptance = change("acceptance", item.acceptance.as_deref(), &i.acceptance);
    store::set_amended(
        conn,
        id,
        &store::Amendment {
            title: title.as_deref(),
            request: request.as_deref(),
            acceptance: acceptance.as_deref(),
            state: to.as_str(),
            reset_rounds: reset,
        },
        at,
    )
    .await?;
    let mut e = ev(at, "amended", &actor, &item);
    e.target_station_id = Some(supplier);
    e.from_state = Some(from.as_str());
    e.to_state = Some(to.as_str());
    e.detail = json!({"reply": i.reply, "changes": Value::Object(changes), "rounds_reset": reset});
    run::append(conn, &mut locks, &[e]).await?;
    reload(conn, id).await
}

// ---------------------------------------------------------------- T5 accept, T6 reject

fn accept_action(item: &ItemRow) -> Action {
    if item.parent_id.is_none() {
        Action::AcceptWorkOrder
    } else {
        Action::Accept {
            customer_station: item.customer_station_id,
        }
    }
}

pub async fn accept(
    conn: &mut PgConnection,
    p: &Principal,
    id: Uuid,
    at: OffsetDateTime,
) -> Result<ItemRow, ApiError> {
    let item = visible(conn, p, id).await?;
    allow(p, &accept_action(&item), "accepting this Work Item")?;
    let actor = event_actor(conn, p).await?;
    let mut locks = Locks::new();
    locks.work_orders(conn, &[item.work_order_id]).await?;
    let item = reload(conn, id).await?;
    if state_of(&item)? != State::InReview {
        return Err(invalid_state("The Work Item is not in_review.", None));
    }
    store::set_state(conn, id, "accepted", at).await?;
    let mut e = ev(at, "accepted", &actor, &item);
    e.from_state = Some("in_review");
    e.to_state = Some("accepted");
    let mut events = vec![e];
    for q in questions::close_open(conn, id, at).await? {
        let mut c = ev(at, "question_closed", &actor, &item);
        c.detail = json!({"question_id": q.to_string(), "reason": "accepted"});
        events.push(c);
    }
    run::append(conn, &mut locks, &events).await?;
    reload(conn, id).await
}

pub async fn reject(
    conn: &mut PgConnection,
    p: &Principal,
    id: Uuid,
    reason: &str,
    at: OffsetDateTime,
) -> Result<ItemRow, ApiError> {
    let item = visible(conn, p, id).await?;
    let action = if item.parent_id.is_none() {
        Action::RejectWorkOrder
    } else {
        Action::Reject {
            customer_station: item.customer_station_id,
        }
    };
    allow(p, &action, "rejecting this Work Item")?;
    text::required("/reason", "reason", reason, text::LONG_TEXT_MAX).map_err(ApiError::field)?;
    let by = p.actor_ref().ok_or_else(ApiError::internal)?;
    let station = match &p.actor {
        Actor::StationWorker { station_id, .. } => Some(*station_id),
        _ => None,
    };
    let actor = event_actor(conn, p).await?;
    let mut locks = Locks::new();
    locks.work_orders(conn, &[item.work_order_id]).await?;
    let item = reload(conn, id).await?;
    if state_of(&item)? != State::InReview {
        return Err(invalid_state("The Work Item is not in_review.", None));
    }
    let rejected_attempt = item.attempt;
    store::insert_rejection(
        conn,
        new_id(),
        id,
        rejected_attempt,
        reason,
        by,
        station,
        at,
    )
    .await?;
    store::set_rejected(conn, id, at).await?;
    let mut e = ev(at, "rejected", &actor, &item);
    e.attempt = rejected_attempt;
    e.target_station_id = Some(item.supplying_station_id);
    e.from_state = Some("in_review");
    e.to_state = Some("in_work");
    e.detail = json!({
        "reason": reason, "rejected_attempt": rejected_attempt, "new_attempt": rejected_attempt + 1,
    });
    let mut events = vec![e];
    pause_check(conn, &item.path, at, item.work_order_id, &mut events).await?;
    run::append(conn, &mut locks, &events).await?;
    reload(conn, id).await
}

// ---------------------------------------------------------------- Cancel

/// Cancel an item that is not finished, with everything below it that is not finished either: each becomes
/// `cancelled`, for good, and its open Questions close. An `accepted` item below stays `accepted`. Budgets and
/// spend stay as they are.
pub async fn cancel(
    conn: &mut PgConnection,
    p: &Principal,
    id: Uuid,
    reason: Option<&str>,
    at: OffsetDateTime,
) -> Result<ItemRow, ApiError> {
    let item = visible(conn, p, id).await?;
    allow(
        p,
        &Action::Cancel {
            customer_station: item.customer_station_id,
        },
        "cancelling this Work Item",
    )?;
    let reason = reason.filter(|r| !r.is_empty());
    if let Some(r) = reason {
        text::optional("/reason", "reason", r, text::LONG_TEXT_MAX).map_err(ApiError::field)?;
    }
    let actor = event_actor(conn, p).await?;
    let wo = item.work_order_id;
    let mut locks = Locks::new();
    locks.work_orders(conn, &[wo]).await?;

    let item = reload(conn, id).await?;
    finished(&item)?;
    let mut to_cancel = Vec::new();
    for r in store::subtree(conn, wo, id).await? {
        let st = State::parse(&r.state).ok_or_else(ApiError::internal)?;
        if !st.is_terminal() {
            to_cancel.push((r, st));
        }
    }
    let mut events = Vec::new();
    for (r, from) in &to_cancel {
        store::set_state(conn, r.id, "cancelled", at).await?;
        events.push(NewEvent {
            at,
            kind: "cancelled",
            actor: actor.clone(),
            work_order_id: wo,
            work_item_id: r.id,
            target_station_id: Some(r.supplying_station_id),
            target_floor_revision_id: None,
            from_state: Some(from.as_str()),
            to_state: Some("cancelled"),
            attempt: r.attempt,
            detail: json!({"reason": reason, "cancelled_with": id.to_string()}),
        });
    }
    for (r, _) in &to_cancel {
        for q in questions::close_open(conn, r.id, at).await? {
            events.push(NewEvent {
                at,
                kind: "question_closed",
                actor: actor.clone(),
                work_order_id: wo,
                work_item_id: r.id,
                target_station_id: None,
                target_floor_revision_id: None,
                from_state: None,
                to_state: None,
                attempt: r.attempt,
                detail: json!({"question_id": q.to_string(), "reason": "cancelled"}),
            });
        }
    }
    run::append(conn, &mut locks, &events).await?;
    reload(conn, id).await
}

// ---------------------------------------------------------------- Budget

pub async fn change_budget(
    conn: &mut PgConnection,
    p: &Principal,
    id: Uuid,
    delta: i64,
    at: OffsetDateTime,
) -> Result<ItemRow, ApiError> {
    let item = visible(conn, p, id).await?;
    allow(
        p,
        &Action::ChangeBudget {
            customer_station: item.customer_station_id,
        },
        "changing this Work Item's Budget",
    )?;
    if delta == 0 {
        return Err(ApiError::field(FieldError::out_of_range(
            "/delta_nano",
            "delta_nano must not be 0",
        )));
    }
    let actor = event_actor(conn, p).await?;
    let mut locks = Locks::new();
    locks.work_orders(conn, &[item.work_order_id]).await?;
    let item = reload(conn, id).await?;
    finished(&item)?;
    let new = work::new_budget(item.budget_nano, delta).map_err(|e| match e {
        BudgetError::Overflow => ApiError::field(FieldError::out_of_range(
            "/delta_nano",
            "the new Budget would leave the 64-bit range",
        )),
        BudgetError::NotPositive => invalid_state(
            "The Budget after this change would not be greater than 0.",
            Some("/delta_nano".into()),
        ),
    })?;
    store::set_budget(conn, id, new, at).await?;
    let mut e = ev(at, "budget_changed", &actor, &item);
    e.detail = json!({
        "delta_nano": nano_s(delta), "old_nano": nano_s(item.budget_nano), "new_nano": nano_s(new),
    });
    let mut events = vec![e];
    pause_check(conn, &item.path, at, item.work_order_id, &mut events).await?;
    resume_check(conn, id, item.work_order_id, at, &mut events).await?;
    run::append(conn, &mut locks, &events).await?;
    reload(conn, id).await
}

pub async fn change_profile(
    conn: &mut PgConnection,
    p: &Principal,
    id: Uuid,
    profile: &str,
    at: OffsetDateTime,
) -> Result<ItemRow, ApiError> {
    let item = visible(conn, p, id).await?;
    allow(
        p,
        &Action::ChangeProfile {
            customer_station: item.customer_station_id,
        },
        "changing this Work Item's profile",
    )?;
    let new = resolve_profile(
        &store::station_profiles(conn, item.supplying_station_id).await?,
        Some(profile),
        "/profile",
    )
    .map_err(ApiError::field)?;
    let actor = event_actor(conn, p).await?;
    let mut locks = Locks::new();
    locks.work_orders(conn, &[item.work_order_id]).await?;
    let item = reload(conn, id).await?;
    finished(&item)?;
    if new == item.profile {
        return Ok(item);
    }
    store::set_profile(conn, id, new.as_deref(), at).await?;
    let mut e = ev(at, "profile_changed", &actor, &item);
    e.target_station_id = Some(item.supplying_station_id);
    e.detail = json!({"old": opt_s(&item.profile), "new": opt_s(&new)});
    run::append(conn, &mut locks, &[e]).await?;
    reload(conn, id).await
}

pub async fn move_cursor(
    conn: &mut PgConnection,
    p: &Principal,
    id: Uuid,
    from: i64,
    to: i64,
    at: OffsetDateTime,
) -> Result<ItemRow, ApiError> {
    let item = visible(conn, p, id).await?;
    allow(
        p,
        &Action::MoveCursor {
            supplier: item.supplying_station_id,
        },
        "moving this Work Item's cursor",
    )?;
    if from < 0 {
        return Err(ApiError::field(FieldError::new(
            "/from",
            FieldCode::OutOfRange,
            "from must be 0 or more",
        )));
    }
    if to < from {
        return Err(ApiError::field(FieldError::new(
            "/to",
            FieldCode::OutOfRange,
            "to must not be before from: a cursor only moves forward",
        )));
    }
    let actor = event_actor(conn, p).await?;
    let mut locks = Locks::new();
    locks.work_orders(conn, &[item.work_order_id]).await?;
    let item = reload(conn, id).await?;
    if item.cursor == to {
        return Ok(item);
    }
    if item.cursor != from {
        return Err(ApiError::conflict(format!(
            "The cursor is at {}, not at {from}.",
            item.cursor
        )));
    }
    let last = history::readable_last_seq(conn, p, item.work_order_id)
        .await?
        .unwrap_or(0);
    if to > last {
        return Err(ApiError::field(FieldError::new(
            "/to",
            FieldCode::OutOfRange,
            format!(
                "to is past {last}, the latest History Event of the Work Order the Station may read"
            ),
        )));
    }
    store::set_cursor(conn, id, to).await?;
    let mut e = ev(at, "cursor_moved", &actor, &item);
    e.detail = json!({"from": from, "to": to});
    run::append(conn, &mut locks, &[e]).await?;
    reload(conn, id).await
}

// ---------------------------------------------------------------- Work Order fields

/// `Some(None)` clears; `None` leaves.
#[derive(Debug, Clone, Default)]
pub struct OrderChangeIn {
    pub customer_id: Option<Option<Uuid>>,
    pub outcome_id: Option<Option<Uuid>>,
    pub due_on: Option<Option<String>>,
}

pub async fn change_work_order(
    conn: &mut PgConnection,
    p: &Principal,
    id: Uuid,
    c: &OrderChangeIn,
    at: OffsetDateTime,
) -> Result<ItemRow, ApiError> {
    let item = visible(conn, p, id).await?;
    if item.parent_id.is_some() {
        return Err(ApiError::not_found());
    }
    allow(
        p,
        &Action::ChangeWorkOrderFields,
        "changing Work Order fields",
    )?;
    if c.customer_id.is_none() && c.outcome_id.is_none() && c.due_on.is_none() {
        return Err(ApiError::field(FieldError::new(
            "",
            FieldCode::Required,
            "at least one of customer_id, outcome_id, due_on is required",
        )));
    }
    // A Work Order a Service Account submitted keeps a customer User: it may be changed, not cleared.
    if matches!(c.customer_id, Some(None)) && item.submitted_by_service_account_id.is_some() {
        return Err(ApiError::field(FieldError::new(
            "/customer_id",
            FieldCode::Required,
            "customer_id cannot be cleared on a Work Order a Service Account submitted",
        )));
    }
    let due = match &c.due_on {
        Some(Some(s)) => Some(Some(parse_due(s).map_err(ApiError::field)?)),
        Some(None) => Some(None),
        None => None,
    };
    if let Some(Some(u)) = c.customer_id
        && !store::user_exists(conn, u).await?
    {
        return Err(invalid_ref("/customer_id".into(), "no such User"));
    }
    if let Some(Some(o)) = c.outcome_id
        && !store::outcome_exists(conn, o).await?
    {
        return Err(invalid_ref("/outcome_id".into(), "no such Outcome"));
    }
    let actor = event_actor(conn, p).await?;
    let mut locks = Locks::new();
    locks.work_orders(conn, &[id]).await?;
    let item = reload(conn, id).await?;
    let mut changes = OrderFields::default();
    let mut events = Vec::new();
    let mut push = |field: &str, old: Value, new: Value| {
        let mut e = ev(at, "work_order_changed", &actor, &item);
        e.detail = json!({"field": field, "old": old, "new": new});
        events.push(e);
    };
    if let Some(n) = c.customer_id
        && n != item.customer_user_id
    {
        push("customer_id", opt_id(item.customer_user_id), opt_id(n));
        changes.customer = Some(n);
    }
    if let Some(n) = c.outcome_id
        && n != item.outcome_id
    {
        push("outcome_id", opt_id(item.outcome_id), opt_id(n));
        changes.outcome = Some(n);
    }
    if let Some(n) = due
        && n != item.due_on
    {
        push("due_on", due_s(item.due_on), due_s(n));
        changes.due_on = Some(n);
    }
    if events.is_empty() {
        return Ok(item);
    }
    store::update_order_fields(conn, id, &changes, at).await?;
    run::append(conn, &mut locks, &events).await?;
    reload(conn, id).await
}

// ---------------------------------------------------------------- Spend

/// The longest model name a Spend Report keeps, in characters.
pub const MODEL_MAX: usize = 200;

pub async fn report_spend(
    conn: &mut PgConnection,
    p: &Principal,
    item_id: Uuid,
    amount: i64,
    usage: &store::SpendUsage,
    at: OffsetDateTime,
) -> Result<store::SpendRow, ApiError> {
    let item = store::get_visible(conn, p, item_id)
        .await?
        .ok_or_else(|| invalid_ref("/work_item_id".into(), "no such Work Item"))?;
    allow(
        p,
        &Action::ReportSpend {
            supplier: item.supplying_station_id,
        },
        "reporting spend on this Work Item",
    )?;
    if amount <= 0 {
        return Err(ApiError::field(FieldError::out_of_range(
            "/amount_nano",
            "amount_nano must be greater than 0",
        )));
    }
    // The tokens and the model are extras: a report is never refused for them, a bad one is not kept.
    let usage = store::SpendUsage {
        input_tokens: usage.input_tokens.filter(|n| *n >= 0),
        output_tokens: usage.output_tokens.filter(|n| *n >= 0),
        cache_read_tokens: usage.cache_read_tokens.filter(|n| *n >= 0),
        cache_write_tokens: usage.cache_write_tokens.filter(|n| *n >= 0),
        model: usage
            .model
            .as_deref()
            .filter(|m| !m.is_empty())
            .map(|m| m.chars().take(MODEL_MAX).collect()),
    };
    let usage = &usage;
    let Actor::StationWorker {
        service_account_id, ..
    } = &p.actor
    else {
        return Err(ApiError::internal());
    };
    let actor = event_actor(conn, p).await?;
    let mut locks = Locks::new();
    locks.work_orders(conn, &[item.work_order_id]).await?;
    let item = reload(conn, item_id).await?;
    let max = store::max_spent(conn, &item.path).await?;
    if max.checked_add(amount).is_none() {
        return Err(ApiError::field(FieldError::out_of_range(
            "/amount_nano",
            "the sum of spend would leave the 64-bit range",
        )));
    }
    store::add_spend(conn, item_id, &item.path, amount, at).await?;
    let report = new_id();
    store::insert_spend_report(
        conn,
        report,
        item_id,
        amount,
        *service_account_id,
        usage,
        at,
    )
    .await?;
    let after = reload(conn, item_id).await?;
    let mut e = ev(at, "spend_reported", &actor, &after);
    e.detail = json!({"amount_nano": nano_s(amount), "spent_nano": nano_s(after.spent_nano)});
    let mut events = vec![e];
    pause_check(conn, &item.path, at, item.work_order_id, &mut events).await?;
    run::append(conn, &mut locks, &events).await?;
    store::get_spend_report(conn, report)
        .await?
        .ok_or_else(ApiError::internal)
}

// ---------------------------------------------------------------- Transcripts

/// The largest part of a transcript, in bytes.
pub const TRANSCRIPT_PART_MAX: usize = 1_048_576;

/// The most a Work Item's transcript keeps, in bytes; what comes after is dropped.
pub const TRANSCRIPT_MAX: i64 = 64 * 1024 * 1024;

/// The line that ends a transcript that passed `TRANSCRIPT_MAX`.
pub const TRANSCRIPT_CUT: &str = "{\"kind\":\"cut\",\"reason\":\"transcript over 64 MB\"}\n";

#[derive(Debug, Clone)]
pub struct TranscriptPart {
    pub seq: i64,
    pub work_item_id: Uuid,
    pub attempt: i32,
    pub turn: i32,
    pub size: usize,
    pub created_at: OffsetDateTime,
}

/// Where a part comes from, as its runner says: the attempt it ran for, and the place of the part in one file of its
/// own (`file` and the byte offset `from`), so that a part sent again is kept once.
#[derive(Debug, Clone, Copy, Default)]
pub struct TranscriptOrigin {
    pub attempt: Option<i32>,
    pub file: Option<Uuid>,
    pub from: Option<i64>,
}

/// Add `body`, JSON lines of the item's session, to its transcript. By the Station Worker of the supplying Station,
/// in any State (a runner sends its last turn after the item is accepted). No History Event: the transcript is
/// not part of History. A part already kept (same file and offset) is answered with the one kept. Past
/// `TRANSCRIPT_MAX` a cut line is kept once and later parts are answered 201 and dropped (`seq` 0, `size` 0).
pub async fn keep_transcript(
    conn: &mut PgConnection,
    p: &Principal,
    item_id: Uuid,
    turn: i64,
    body: &str,
    origin: TranscriptOrigin,
    at: OffsetDateTime,
) -> Result<TranscriptPart, ApiError> {
    let item = visible(conn, p, item_id).await?;
    allow(
        p,
        &Action::KeepTranscript {
            supplier: item.supplying_station_id,
        },
        "keeping the transcript of this Work Item",
    )?;
    let turn = i32::try_from(turn)
        .ok()
        .filter(|t| *t >= 0)
        .ok_or_else(|| {
            ApiError::field(FieldError::out_of_range(
                "/turn",
                "turn is a whole number from 0",
            ))
        })?;
    if body.is_empty() {
        return Err(ApiError::field(FieldError::required("/jsonl", "jsonl")));
    }
    if body.len() > TRANSCRIPT_PART_MAX {
        return Err(ApiError::field(FieldError::new(
            "/jsonl",
            FieldCode::TooLong,
            format!("jsonl is at most {TRANSCRIPT_PART_MAX} bytes; send it in parts"),
        )));
    }
    let Actor::StationWorker {
        service_account_id, ..
    } = &p.actor
    else {
        return Err(ApiError::internal());
    };
    // the attempt the runner ran for, unless it names one that is not (yet) the item's
    let attempt = origin
        .attempt
        .filter(|a| (1..=item.attempt).contains(a))
        .unwrap_or(item.attempt);
    let place = match (origin.file, origin.from) {
        (Some(f), Some(o)) if o >= 0 => Some((f, o)),
        _ => None,
    };
    let kept = store::transcript_size(conn, item_id).await?;
    let skipped = || TranscriptPart {
        seq: 0,
        work_item_id: item_id,
        attempt,
        turn,
        size: 0,
        created_at: at,
    };
    if kept >= TRANSCRIPT_MAX {
        return Ok(skipped());
    }
    let (row, fresh) = store::insert_transcript_part(
        conn,
        item_id,
        attempt,
        turn,
        body,
        place,
        *service_account_id,
        at,
    )
    .await?;
    if fresh && kept + i64::try_from(body.len()).unwrap_or(i64::MAX) >= TRANSCRIPT_MAX {
        store::insert_transcript_part(
            conn,
            item_id,
            attempt,
            turn,
            TRANSCRIPT_CUT,
            None,
            *service_account_id,
            at,
        )
        .await?;
    }
    Ok(TranscriptPart {
        seq: row.seq,
        work_item_id: item_id,
        attempt: row.attempt,
        turn: row.turn,
        size: usize::try_from(row.size).unwrap_or(0),
        created_at: row.created_at,
    })
}

/// Whether `p` may read the item's transcript: Users and Service Accounts who may read the item, and the Station
/// Worker of the item's customer Station (a transcript holds all that the agent read, so no other Station Worker).
pub async fn check_transcript_reader(
    conn: &mut PgConnection,
    p: &Principal,
    item_id: Uuid,
) -> Result<(), ApiError> {
    let item = store::get_item(conn, item_id)
        .await?
        .ok_or_else(ApiError::not_found)?;
    allow(
        p,
        &Action::Read(Read::Transcript {
            customer_station: item.customer_station_id,
        }),
        "reading the transcript of a Work Item",
    )?;
    visible(conn, p, item_id).await.map(|_| ())
}
