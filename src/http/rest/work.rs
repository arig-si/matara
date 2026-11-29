//! Work (SPEC §5.5): Work Orders, Work Items, transitions, Budget, Rejections, Attachments, Spend Reports.
//! The History list and stream are S7.

use super::common::{
    Filters, IDEMPOTENCY_KEY_DOC, PageParams, Patch, ReadErrors, WriteErrors, allow, now, path_id,
    reply, write,
};
use crate::{
    app::{
        run,
        work::{self as app, AttachmentIn, CreateChildIn, OrderChangeIn, SubmitIn},
    },
    domain::{
        error::{FieldCode, FieldError},
        ids::{Uuid, parse_id},
        nano::Nano,
        policy::{Action, Read},
        principal::Principal,
        station::harness_for,
        time as wire_time,
        work::{State, current_station},
    },
    http::{
        AppState, IdempotentReply,
        auth::Authed,
        extract::{IdempotencyKey, Json, Page, parse_json},
        problem::ApiError,
    },
    page_schema,
    store::{
        page::Paged,
        work::{
            self as store, AttachmentRow, ItemFilter, ItemOrder, ItemRow, RejectionRow, RunRow,
            SpendRow,
        },
    },
};
use axum::{
    body::Bytes,
    extract::{Path, State as AxumState},
};
use serde::{Deserialize, Serialize};
use serde_json::json;
use time::{OffsetDateTime, format_description::well_known::Iso8601};
use utoipa::{IntoParams, ToSchema};
use utoipa_axum::{router::OpenApiRouter, routes};

pub fn router() -> OpenApiRouter<AppState> {
    OpenApiRouter::new()
        .routes(routes!(list_work_orders, submit_work_order))
        .routes(routes!(get_work_order, change_work_order))
        .routes(routes!(list_work_items, create_work_item))
        .routes(routes!(list_floor_runs))
        .routes(routes!(get_work_item, change_work_item))
        .routes(routes!(commit_work_item))
        .routes(routes!(push_back_work_item))
        .routes(routes!(amend_work_item))
        .routes(routes!(return_work_item))
        .routes(routes!(accept_work_item))
        .routes(routes!(reject_work_item))
        .routes(routes!(cancel_work_item))
        .routes(routes!(retry_work_item))
        .routes(routes!(change_budget))
        .routes(routes!(move_cursor))
        .routes(routes!(report_actual))
        .routes(routes!(report_session))
        .routes(routes!(list_rejections))
        .routes(routes!(list_attachments))
        .routes(routes!(list_spend_reports, report_spend))
        .routes(routes!(keep_transcript))
        .routes(routes!(get_transcript))
}

// ---------------------------------------------------------------- shapes

/// Who submitted a Work Order: a User, or (ADR-0015) a member-or-higher Service Account without a Station.
#[derive(Debug, Serialize, ToSchema)]
pub struct SubmittedBy {
    /// `user` or `service_account`.
    pub kind: &'static str,
    pub id: String,
}

#[derive(Debug, Serialize, ToSchema)]
pub struct WorkItemOut {
    pub id: String,
    /// `work_item`, or `work_order` for a root item.
    pub kind: &'static str,
    pub title: String,
    pub request: String,
    pub acceptance: Option<String>,
    pub result: Option<String>,
    pub parent_id: Option<String>,
    pub work_order_id: String,
    pub customer_station_id: Option<String>,
    pub supplying_station_id: String,
    /// The supplier while `in_handoff`, `in_work` or `paused`; the
    /// customer while `pushed_back`, `in_review`, `accepted` or `cancelled`. `null` for a Work Order in
    /// `pushed_back`, `in_review`, `accepted` or `cancelled` (its customer is a User, not a Station).
    pub current_station_id: Option<String>,
    /// Nanodollars as a digit string.
    #[schema(value_type = String)]
    pub budget_nano: Nano,
    /// `in_handoff`, `pushed_back`, `in_work`, `in_review`, `paused`, `accepted` or `cancelled`. The last two
    /// are final. This is where the item stands in the flow, not whether its Station is working on it now.
    pub state: String,
    pub attempt: i32,
    #[schema(value_type = String)]
    pub own_spend_nano: Nano,
    #[schema(value_type = String)]
    pub spent_nano: Nano,
    pub depth: i32,
    pub children_count: i64,
    pub accepted_children_count: i64,
    /// Children that were cancelled. The children still open are `children_count` less this and
    /// `accepted_children_count`.
    pub cancelled_children_count: i64,
    /// Ids of the Work Items this one verifies, sorted.
    pub verifies_ids: Vec<String>,
    /// The run profile of the supplying Station this item runs with; `null` when that Station has no profiles.
    pub profile: Option<String>,
    /// The History seq up to which the supplying Station has seen what concerns this Work Item; 0 at first.
    pub cursor: i64,
    /// The supplier's understanding when it last committed; `null` before it commits and after an amendment
    /// sends the item back to handoff.
    pub commitment: Option<String>,
    /// Push backs since handoff last started; at `handoff_rounds` the supplier must commit.
    pub push_back_round: i32,
    /// The `handoff_rounds` of the Work Order's Floor Revision.
    pub handoff_rounds: i32,
    /// What Matara wants of the runner of the supplying Station, worked out from the State and the Questions the
    /// item waits on; no caller sets it (ADR-0022).
    pub wanted: WantedOut,
    /// What the infrastructure that runs the supplying Station reports actually happens; `null` until it reports
    /// (ADR-0022).
    pub actual: Option<ActualOut>,
    /// What the runner of the supplying Station reports about the session; `null` until it reports (ADR-0023).
    pub session: Option<SessionOut>,
    /// When Matara last heard the runner's heartbeat, and of which run; `null` before the first (ADR-0026).
    pub heard: Option<HeardOut>,
    /// Matara's finding that the runner of `run` did not respond, and so asked for a new run (`wanted.run`); `null`
    /// when there is none, and again once a runner of a newer run is heard (ADR-0026).
    pub not_responding: Option<NotRespondingOut>,
    pub state_changed_at: String,
    pub created_at: String,
    pub updated_at: String,
}

/// What Matara wants of a Work Item's runner (ADR-0022). Matara enforces nothing from it: the infrastructure
/// converges on it.
#[derive(Debug, Serialize, ToSchema)]
pub struct WantedOut {
    /// `running` (in_handoff or in_work, and its supplier waits on no Question and it is not held), `idle`
    /// (pushed_back, in_review or paused, its supplier waits on the answer to a Question, or it is held: keep it,
    /// it has nothing to do) or `stopped`
    /// (accepted or cancelled: nothing needs to run for it again).
    pub value: String,
    /// The oldest open Question its supplier asked about it with `wait: true`; `null` when none.
    pub question_id: Option<String>,
    /// Why `value` is `idle`: `question`, `customer` (pushed_back or in_review), `budget` (paused), `held_gave_up`
    /// (the runner gave up on the item), `held_crashes` (its actor crashed 3 times in a row) or
    /// `held_not_responding` (Matara found its runner not responding 3 times in a row, ADR-0026). A held item stays
    /// `idle` until its customer asks for a retry with `POST /work_items/{id}/retry`, or amends, rejects or cancels
    /// it; nothing else starts it again. `null` while `running` or `stopped`.
    pub reason: Option<String>,
    /// With a `held_` reason: why, in the runner's, the operator's or Matara's words; otherwise `null`.
    pub detail: Option<String>,
    /// When `value` or `question_id` last changed, or a hold (`held_gave_up`, `held_crashes`) started or ended
    /// showing as `reason`; a change among `question`, `customer` and `budget` leaves it as it was.
    pub since: String,
    /// The lowest run Matara wants (ADR-0026): above `actual.run` when Matara found the runner not responding and
    /// asks the infrastructure to replace it with a new run. `0` until then.
    pub run: i32,
}

/// What Matara last heard of a Work Item's runner (ADR-0026).
#[derive(Debug, Serialize, ToSchema)]
pub struct HeardOut {
    /// Matara's clock.
    pub at: String,
    /// The run the runner named; `null` when it did not know it yet.
    pub run: Option<i32>,
}

/// Matara found a Work Item's runner not responding (ADR-0026).
#[derive(Debug, Serialize, ToSchema)]
pub struct NotRespondingOut {
    /// When Matara found it (its clock).
    pub since: String,
    /// The run that did not respond.
    pub run: i32,
    /// When that runner was last heard; `null` when it never was.
    pub heard_at: Option<String>,
}

/// What actually happens to a Work Item, as reported by the infrastructure that runs its Floor (ADR-0022, ADR-0024).
#[derive(Debug, Serialize, ToSchema)]
pub struct ActualOut {
    /// `running`, `waiting` (the infrastructure wants to run it and cannot yet), `suspended` (kept, not running),
    /// `stopped` (nothing runs for it) or `crashed`.
    pub value: String,
    /// What it waits for, set only with `waiting`.
    pub waiting_for: Option<String>,
    /// Free text from the reporter, such as why it crashed.
    pub reason: Option<String>,
    /// When the report last changed.
    pub since: String,
    /// Crashes in a row, as the operator reports them; `0` until it does.
    pub crashes: i32,
    /// The generation of the actor: the operator adds one on each start and wake; `0` until it reports.
    pub run: i32,
}

/// What the runner of a Work Item's supplying Station reports about the session (ADR-0023).
#[derive(Debug, Serialize, ToSchema)]
pub struct SessionOut {
    /// `working` (a turn is in flight), `idle` (between turns), `waiting` (no turn until `until` or an event),
    /// `retrying` (a turn failed, it is sent again at `until`) or `gave_up` (the runner stopped trying).
    pub status: String,
    /// What it waits for (`waiting` only), such as `model_account`.
    pub waiting_for: Option<String>,
    /// When it takes a turn again (`waiting`, when the runner knows; `retrying`).
    pub until: Option<String>,
    pub reason: Option<String>,
    /// `retrying` only: the number of this try and of tries allowed.
    pub retry: Option<i32>,
    pub retries: Option<i32>,
    /// The turn the report is about.
    pub turn: Option<i32>,
    /// The `run` of the actor the runner reported for.
    pub run: Option<i32>,
    /// When Matara stored the report (its own clock).
    pub since: String,
}

/// A Work Order: a Work Item with `kind: "work_order"` and the fields only a Work Order has.
#[derive(Debug, Serialize, ToSchema)]
pub struct WorkOrderOut {
    #[serde(flatten)]
    pub item: WorkItemOut,
    pub floor_id: String,
    pub floor_revision_id: String,
    /// Who submitted it. A Service Account without a Station and with role member or higher MAY submit Work
    /// Orders (ADR-0015), so this is a User or a Service Account.
    pub submitted_by: SubmittedBy,
    /// The id of `submitted_by`, kept for the sketch's shape.
    pub submitted_by_id: String,
    pub customer_id: Option<String>,
    pub outcome_id: Option<String>,
    /// `YYYY-MM-DD`.
    pub due_on: Option<String>,
    pub descendants_count: i64,
}

/// A Work Item, or a Work Order for a root item; discriminated by `kind`.
#[derive(Debug, Serialize, ToSchema)]
#[serde(untagged)]
#[schema(discriminator(property_name = "kind"))]
pub enum WorkAny {
    Item(Box<WorkItemOut>),
    Order(Box<WorkOrderOut>),
}

fn id_s(u: Uuid) -> String {
    u.to_string()
}

fn wanted_out(
    value: &str,
    question_id: Option<Uuid>,
    reason: &Option<String>,
    held_detail: &Option<String>,
    since: OffsetDateTime,
    run: i32,
) -> WantedOut {
    WantedOut {
        value: value.to_owned(),
        question_id: question_id.map(id_s),
        reason: reason.clone(),
        detail: reason
            .as_deref()
            .filter(|w| w.starts_with("held_"))
            .and(held_detail.clone()),
        since: wire_time::format(since),
        run,
    }
}

fn actual_out(
    value: &Option<String>,
    since: Option<OffsetDateTime>,
    waiting_for: &Option<String>,
    reason: &Option<String>,
    crashes: i32,
    run: i32,
) -> Option<ActualOut> {
    match (value, since) {
        (Some(v), Some(since)) => Some(ActualOut {
            value: v.clone(),
            waiting_for: waiting_for.clone(),
            reason: reason.clone(),
            since: wire_time::format(since),
            crashes,
            run,
        }),
        _ => None,
    }
}

fn item_out(r: &ItemRow) -> WorkItemOut {
    let state = State::parse(&r.state).unwrap_or(State::InWork);
    WorkItemOut {
        id: id_s(r.id),
        kind: if r.parent_id.is_none() {
            "work_order"
        } else {
            "work_item"
        },
        title: r.title.clone(),
        request: r.request.clone(),
        acceptance: r.acceptance.clone(),
        result: r.result.clone(),
        parent_id: r.parent_id.map(id_s),
        work_order_id: id_s(r.work_order_id),
        customer_station_id: r.customer_station_id.map(id_s),
        supplying_station_id: id_s(r.supplying_station_id),
        current_station_id: current_station(state, r.supplying_station_id, r.customer_station_id)
            .map(id_s),
        budget_nano: Nano(r.budget_nano),
        state: r.state.clone(),
        attempt: r.attempt,
        own_spend_nano: Nano(r.own_spend_nano),
        spent_nano: Nano(r.spent_nano),
        depth: r.depth,
        children_count: r.children_count,
        accepted_children_count: r.accepted_children_count,
        cancelled_children_count: r.cancelled_children_count,
        verifies_ids: r.verifies_ids.iter().copied().map(id_s).collect(),
        profile: r.profile.clone(),
        cursor: r.cursor,
        commitment: r.commitment.clone(),
        push_back_round: r.push_back_round,
        handoff_rounds: r.handoff_rounds,
        wanted: wanted_out(
            &r.wanted,
            r.wanted_question_id,
            &r.wanted_reason,
            &r.held_detail,
            r.wanted_since,
            r.wanted_run,
        ),
        actual: actual_out(
            &r.actual,
            r.actual_since,
            &r.actual_waiting_for,
            &r.actual_reason,
            r.actual_crashes,
            r.actual_run,
        ),
        session: match (&r.session_status, r.session_since) {
            (Some(v), Some(since)) => Some(SessionOut {
                status: v.clone(),
                waiting_for: r.session_waiting_for.clone(),
                until: r.session_until.map(wire_time::format),
                reason: r.session_reason.clone(),
                retry: r.session_retry,
                retries: r.session_retries,
                turn: r.session_turn,
                run: r.session_run,
                since: wire_time::format(since),
            }),
            _ => None,
        },
        heard: r.heard_at.map(|at| HeardOut {
            at: wire_time::format(at),
            run: r.heard_run,
        }),
        not_responding: match (r.not_responding_at, r.not_responding_run) {
            (Some(since), Some(run)) => Some(NotRespondingOut {
                since: wire_time::format(since),
                run,
                heard_at: r.not_responding_heard_at.map(wire_time::format),
            }),
            _ => None,
        },
        state_changed_at: wire_time::format(r.state_changed_at),
        created_at: wire_time::format(r.created_at),
        updated_at: wire_time::format(r.updated_at),
    }
}

pub fn work_out(r: &ItemRow) -> WorkAny {
    let item = item_out(r);
    if r.parent_id.is_some() {
        return WorkAny::Item(Box::new(item));
    }
    let by = match (r.submitted_by_user_id, r.submitted_by_service_account_id) {
        (Some(u), _) => SubmittedBy {
            kind: "user",
            id: id_s(u),
        },
        (_, Some(s)) => SubmittedBy {
            kind: "service_account",
            id: id_s(s),
        },
        _ => unreachable!("a Work Order row has a submitter (table CHECK)"),
    };
    WorkAny::Order(Box::new(WorkOrderOut {
        item,
        floor_id: r.floor_id.map(id_s).unwrap_or_default(),
        floor_revision_id: r.floor_revision_id.map(id_s).unwrap_or_default(),
        submitted_by_id: by.id.clone(),
        submitted_by: by,
        customer_id: r.customer_user_id.map(id_s),
        outcome_id: r.outcome_id.map(id_s),
        due_on: r.due_on.and_then(|d| d.format(&Iso8601::DATE).ok()),
        descendants_count: r.descendants_count.unwrap_or(0),
    }))
}

fn page_out(p: Paged<ItemRow>) -> Json<Paged<WorkAny>> {
    Json(Paged {
        data: p.data.iter().map(work_out).collect(),
        next_cursor: p.next_cursor,
    })
}

#[derive(Debug, Serialize, ToSchema)]
pub struct ActorOut {
    /// `user` or `service_account`.
    pub kind: &'static str,
    pub id: String,
    pub station_id: Option<String>,
    pub name: String,
}

#[derive(Debug, Serialize, ToSchema)]
pub struct RejectionOut {
    pub id: String,
    /// Always `rejection`.
    pub kind: &'static str,
    pub work_item_id: String,
    /// The attempt that was rejected.
    pub attempt: i32,
    pub reason: String,
    pub actor: ActorOut,
    pub at: String,
    pub created_at: String,
    pub updated_at: String,
}

impl From<RejectionRow> for RejectionOut {
    fn from(r: RejectionRow) -> Self {
        let (kind, id) = match (r.actor_user_id, r.actor_service_account_id) {
            (Some(u), _) => ("user", u),
            (_, Some(s)) => ("service_account", s.to_owned()),
            _ => ("user", Uuid::nil()),
        };
        RejectionOut {
            id: id_s(r.id),
            kind: "rejection",
            work_item_id: id_s(r.work_item_id),
            attempt: r.attempt,
            reason: r.reason,
            actor: ActorOut {
                kind,
                id: id_s(id),
                station_id: r.actor_station_id.map(id_s),
                name: r.actor_name,
            },
            at: wire_time::format(r.at),
            created_at: wire_time::format(r.created_at),
            updated_at: wire_time::format(r.updated_at),
        }
    }
}

#[derive(Debug, Serialize, ToSchema)]
pub struct AttachmentOut {
    pub id: String,
    /// Always `attachment`.
    pub kind: &'static str,
    pub work_item_id: String,
    /// `create` or `return`.
    pub attached_on: String,
    pub attempt: i32,
    pub label: String,
    /// Set for a link; `null` for a File.
    pub url: Option<String>,
    /// Set for a File; `null` for a link.
    pub file: Option<AttachedFileOut>,
    pub created_at: String,
    pub updated_at: String,
}

#[derive(Debug, Serialize, ToSchema)]
pub struct AttachedFileOut {
    pub floor_id: String,
    pub sha256: String,
    pub size: i64,
    pub media_type: String,
}

impl From<AttachmentRow> for AttachmentOut {
    fn from(r: AttachmentRow) -> Self {
        AttachmentOut {
            id: id_s(r.id),
            kind: "attachment",
            work_item_id: id_s(r.work_item_id),
            attached_on: r.attached_on,
            attempt: r.attempt,
            label: r.label,
            url: r.url,
            file: match (
                r.file_floor_id,
                r.file_sha256,
                r.file_size,
                r.file_media_type,
            ) {
                (Some(floor), Some(sha256), Some(size), Some(media_type)) => {
                    Some(AttachedFileOut {
                        floor_id: id_s(floor),
                        sha256,
                        size,
                        media_type,
                    })
                }
                _ => None,
            },
            created_at: wire_time::format(r.created_at),
            updated_at: wire_time::format(r.updated_at),
        }
    }
}

#[derive(Debug, Serialize, ToSchema)]
pub struct SpendReportOut {
    pub id: String,
    /// Always `spend_report`.
    pub kind: &'static str,
    pub work_item_id: String,
    #[schema(value_type = String)]
    pub amount_nano: Nano,
    pub service_account_id: String,
    pub station_id: String,
    /// The turn's tokens and the model they are of, as the runner reported them; `null` when it did not.
    pub input_tokens: Option<i64>,
    pub output_tokens: Option<i64>,
    pub cache_read_tokens: Option<i64>,
    pub cache_write_tokens: Option<i64>,
    pub model: Option<String>,
    pub at: String,
    pub created_at: String,
    pub updated_at: String,
}

impl From<SpendRow> for SpendReportOut {
    fn from(r: SpendRow) -> Self {
        SpendReportOut {
            id: id_s(r.id),
            kind: "spend_report",
            work_item_id: id_s(r.work_item_id),
            amount_nano: Nano(r.amount_nano),
            service_account_id: id_s(r.service_account_id),
            station_id: id_s(r.station_id),
            input_tokens: r.input_tokens,
            output_tokens: r.output_tokens,
            cache_read_tokens: r.cache_read_tokens,
            cache_write_tokens: r.cache_write_tokens,
            model: r.model,
            at: wire_time::format(r.at),
            created_at: wire_time::format(r.created_at),
            updated_at: wire_time::format(r.updated_at),
        }
    }
}

page_schema!(WorkPage, WorkAny);
page_schema!(WorkOrderPage, WorkOrderOut);
page_schema!(RejectionPage, RejectionOut);
page_schema!(AttachmentPage, AttachmentOut);
page_schema!(SpendReportPage, SpendReportOut);

// ---------------------------------------------------------------- helpers

pub fn read_work(p: &Principal) -> Result<(), ApiError> {
    allow(
        p,
        &Action::Read(Read::Work {
            visible_to_worker: true,
        }),
        "reading Work Items",
    )
}

/// A reference field: a malformed id names no record (`422 invalid_reference`).
fn ref_id(pointer: &str, s: &str) -> Result<Uuid, ApiError> {
    parse_id(s).ok_or_else(|| {
        ApiError::field(FieldError::new(
            pointer,
            FieldCode::InvalidReference,
            format!("{pointer} does not name a record"),
        ))
    })
}

fn opt_ref(pointer: &str, s: &Option<String>) -> Result<Option<Uuid>, ApiError> {
    s.as_deref().map(|s| ref_id(pointer, s)).transpose()
}

fn state_filter(f: &Filters) -> Result<Option<String>, ApiError> {
    match f.text("state") {
        None => Ok(None),
        Some(s) if State::parse(s).is_some() => Ok(Some(s.to_owned())),
        Some(_) => Err(ApiError::field(FieldError::invalid_format(
            "state",
            "state must be in_handoff, pushed_back, in_work, in_review, paused, accepted or cancelled",
        ))),
    }
}

fn item_filter(f: &Filters) -> Result<ItemFilter, ApiError> {
    Ok(ItemFilter {
        floor_id: f.id("floor_id")?,
        floor_revision_id: f.id("floor_revision_id")?,
        outcome_id: f.id("outcome_id")?,
        customer_id: f.id("customer_id")?,
        work_order_id: f.id("work_order_id")?,
        parent_id: f.id("parent_id")?,
        supplying_station_id: f.id("supplying_station_id")?,
        customer_station_id: f.id("customer_station_id")?,
        current_station_id: f.id("current_station_id")?,
        verifies_id: f.id("verifies_id")?,
        state: state_filter(f)?,
    })
}

#[derive(IntoParams)]
#[into_params(parameter_in = Query)]
#[allow(dead_code)]
pub struct WorkOrderFilters {
    pub floor_id: Option<String>,
    pub floor_revision_id: Option<String>,
    pub outcome_id: Option<String>,
    pub customer_id: Option<String>,
    /// `in_handoff`, `pushed_back`, `in_work`, `in_review`, `paused`, `accepted` or `cancelled`. The last two
    /// are final. This is where the item stands in the flow, not whether its Station is working on it now.
    pub state: Option<String>,
}

#[derive(IntoParams)]
#[into_params(parameter_in = Query)]
#[allow(dead_code)]
pub struct WorkItemFilters {
    pub work_order_id: Option<String>,
    pub parent_id: Option<String>,
    pub supplying_station_id: Option<String>,
    pub customer_station_id: Option<String>,
    pub current_station_id: Option<String>,
    /// Items that verify this Work Item.
    pub verifies_id: Option<String>,
    /// `in_handoff`, `pushed_back`, `in_work`, `in_review`, `paused`, `accepted` or `cancelled`. The last two
    /// are final. This is where the item stands in the flow, not whether its Station is working on it now.
    pub state: Option<String>,
    /// `created` (default): `created_at`, `id`. `tree`: `work_order_id`, then depth-first by path.
    pub order: Option<String>,
}

#[derive(IntoParams)]
#[into_params(parameter_in = Query)]
#[allow(dead_code)]
pub struct ItemIdFilter {
    pub work_item_id: Option<String>,
}

const ID_PARAM: &str = "Work Item id";

// ---------------------------------------------------------------- Work Orders

/// Work Orders.
///
/// Newest first: `created_at` descending, then `id` descending. Station Workers see only those they can read.
#[utoipa::path(
    get, path = "/work_orders", tag = "work", operation_id = "listWorkOrders",
    security(("bearer" = [])), params(PageParams, WorkOrderFilters),
    responses((status = 200, description = "A page of Work Orders, newest first (created_at desc, id desc)", body = WorkOrderPage), ReadErrors)
)]
pub async fn list_work_orders(
    AxumState(state): AxumState<AppState>,
    Authed(p): Authed,
    page: Page,
    filters: Filters,
) -> Result<Json<Paged<WorkAny>>, ApiError> {
    read_work(&p)?;
    let f = ItemFilter {
        work_order_id: None,
        parent_id: None,
        supplying_station_id: None,
        customer_station_id: None,
        current_station_id: None,
        verifies_id: None,
        ..item_filter(&filters)?
    };
    let mut conn = state.pool.acquire().await?;
    Ok(page_out(
        store::list_work_orders(&mut conn, &p, &f, &page).await?,
    ))
}

#[derive(Debug, Clone, Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct SubmitBody {
    pub floor_id: String,
    /// Default: the Floor's Default Revision at the time of submission.
    pub floor_revision_id: Option<String>,
    /// At most 1,000 characters.
    pub title: String,
    /// At most 100,000 characters.
    pub request: String,
    /// At most 100,000 characters.
    pub acceptance: Option<String>,
    /// Greater than 0; a digit string or JSON integer.
    #[schema(value_type = String)]
    pub budget_nano: Nano,
    /// The User who is the Work Order's customer. Required when a Service Account submits (`422 invalid_field`,
    /// code `required` at `/customer_id`); a User may leave it out.
    pub customer_id: Option<String>,
    pub outcome_id: Option<String>,
    /// `YYYY-MM-DD`.
    pub due_on: Option<String>,
    /// A run profile of the top group's Root Station. Default: its recommended profile, none when it has none.
    pub profile: Option<String>,
    /// The Work Order's inputs, Attachments of its root Work Item, same shape and rules as `attachments` of
    /// `POST /work_items`: each a `label` and exactly one of `url` and `file_sha256` (a File of this Floor, uploaded
    /// first). At most 100.
    pub attachments: Option<Vec<AttachmentBody>>,
}

/// Submit a Work Order (T1).
///
/// Freezes the Floor Revision it runs on and puts the Work Order `in_handoff` on the top group's Root Station.
/// A User with role member or higher, or a Service Account without
/// a Station and with role member or higher (ADR-0015), MAY submit; Station Workers MAY NOT. `submitted_by` of the
/// result tells which. A Service Account MUST name a customer User in `customer_id`, else `422 invalid_field` (`required`,
/// or `invalid_reference` when it names no User). `attachments` are the inputs of the root Work Item; a File must
/// already be uploaded to the Floor (`422 invalid_reference` at `/attachments/{i}/file_sha256` otherwise). Refused with 409 `invalid_state` if a group of the Revision has no Root Station.
#[utoipa::path(
    post, path = "/work_orders", tag = "work", operation_id = "submitWorkOrder",
    security(("bearer" = [])),
    params(("Idempotency-Key" = String, Header, description = IDEMPOTENCY_KEY_DOC)),
    request_body = SubmitBody,
    responses((status = 201, description = "The Work Order submitted", body = WorkOrderOut), WriteErrors)
)]
pub async fn submit_work_order(
    AxumState(state): AxumState<AppState>,
    Authed(p): Authed,
    key: IdempotencyKey,
    Json(body): Json<SubmitBody>,
) -> Result<IdempotentReply, ApiError> {
    allow(&p, &Action::SubmitWorkOrder, "submitting Work Orders")?;
    let input = SubmitIn {
        floor_id: ref_id("/floor_id", &body.floor_id)?,
        floor_revision_id: opt_ref("/floor_revision_id", &body.floor_revision_id)?,
        title: body.title.clone(),
        request: body.request.clone(),
        acceptance: body.acceptance.clone(),
        budget_nano: body.budget_nano.0,
        customer_id: opt_ref("/customer_id", &body.customer_id)?,
        outcome_id: opt_ref("/outcome_id", &body.outcome_id)?,
        due_on: body.due_on.clone(),
        profile: body.profile.clone(),
        attachments: attachments_in(&body.attachments),
    };
    let principal = p.clone();
    write(
        &state,
        &p,
        key,
        "POST",
        "/work_orders",
        &body,
        move |conn| {
            let (principal, input) = (principal.clone(), input.clone());
            Box::pin(async move {
                let row = app::submit_work_order(conn, &principal, &input, now()).await?;
                reply(201, &work_out(&row))
            })
        },
    )
    .await
}

/// A Work Order.
///
/// A Station Worker reads a Work Order when it may read any Work Item of it (domain §8.2): the Work Order alone, not its
/// History, Rejections, Questions or the other items of its tree.
#[utoipa::path(
    get, path = "/work_orders/{id}", tag = "work", operation_id = "getWorkOrder",
    security(("bearer" = [])),
    params(("id" = String, Path, description = "Work Order id")),
    responses((status = 200, description = "The Work Order", body = WorkOrderOut), ReadErrors)
)]
pub async fn get_work_order(
    AxumState(state): AxumState<AppState>,
    Authed(p): Authed,
    Path(id): Path<String>,
) -> Result<Json<WorkAny>, ApiError> {
    read_work(&p)?;
    let mut conn = state.pool.acquire().await?;
    let row = store::get_readable_work_order(&mut conn, &p, path_id(&id)?)
        .await?
        .ok_or_else(ApiError::not_found)?;
    Ok(Json(work_out(&row)))
}

#[derive(Debug, Clone, Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct ChangeWorkOrderBody {
    /// `null` clears, except on a Work Order a Service Account submitted: there it is `422 invalid_field` (`required`);
    /// naming another User changes it.
    #[serde(default, skip_serializing_if = "Patch::is_absent")]
    #[schema(value_type = Option<String>)]
    pub customer_id: Patch<String>,
    /// `null` clears.
    #[serde(default, skip_serializing_if = "Patch::is_absent")]
    #[schema(value_type = Option<String>)]
    pub outcome_id: Patch<String>,
    /// `YYYY-MM-DD`; `null` clears.
    #[serde(default, skip_serializing_if = "Patch::is_absent")]
    #[schema(value_type = Option<String>)]
    pub due_on: Patch<String>,
}

/// Change Work Order fields.
///
/// At least one of `customer_id`, `outcome_id`, `due_on`; allowed in any State. Each field whose value changes
/// writes a `work_order_changed` History Event with the old and new value. A Work Order a Service Account
/// submitted always keeps a customer User, so clearing its `customer_id` is refused.
#[utoipa::path(
    patch, path = "/work_orders/{id}", tag = "work", operation_id = "changeWorkOrder",
    security(("bearer" = [])),
    params(("id" = String, Path, description = "Work Order id"),
           ("Idempotency-Key" = String, Header, description = IDEMPOTENCY_KEY_DOC)),
    request_body = ChangeWorkOrderBody,
    responses((status = 200, description = "The Work Order changed", body = WorkOrderOut), WriteErrors)
)]
pub async fn change_work_order(
    AxumState(state): AxumState<AppState>,
    Authed(p): Authed,
    key: IdempotencyKey,
    Path(id): Path<String>,
    Json(body): Json<ChangeWorkOrderBody>,
) -> Result<IdempotentReply, ApiError> {
    change_work_order_cmd(&state, &p, key, Channel::Rest, &id, body).await
}

/// Where a write came from: REST, or a WebSocket command. Both run the same function with the same authorization,
/// idempotency store and Problems; the channel only changes the request fingerprint, so a key used on one channel
/// and replayed on the other is a reuse, not a replay.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Channel {
    Rest,
    Ws,
}

impl Channel {
    pub fn route(
        self,
        rest_method: &'static str,
        rest_path: String,
        command: &str,
    ) -> (&'static str, String) {
        match self {
            Channel::Rest => (rest_method, rest_path),
            Channel::Ws => ("WS", command.to_owned()),
        }
    }
}

pub async fn change_work_order_cmd(
    state: &AppState,
    p: &Principal,
    key: IdempotencyKey,
    ch: Channel,
    id: &str,
    body: ChangeWorkOrderBody,
) -> Result<IdempotentReply, ApiError> {
    let id = path_id(id)?;
    allow(
        p,
        &Action::ChangeWorkOrderFields,
        "changing Work Order fields",
    )?;
    let ref_patch = |pointer: &str, v: &Patch<String>| -> Result<Option<Option<Uuid>>, ApiError> {
        match v {
            Patch::Absent => Ok(None),
            Patch::Null => Ok(Some(None)),
            Patch::Value(s) => Ok(Some(Some(ref_id(pointer, s)?))),
        }
    };
    let input = OrderChangeIn {
        customer_id: ref_patch("/customer_id", &body.customer_id)?,
        outcome_id: ref_patch("/outcome_id", &body.outcome_id)?,
        due_on: body.due_on.clone().nullable(),
    };
    let principal = p.clone();
    let (method, route) = ch.route(
        "PATCH",
        format!("/work_orders/{id}"),
        &format!("change_work_order {id}"),
    );
    write(state, p, key, method, &route, &body, move |conn| {
        let (principal, input) = (principal.clone(), input.clone());
        Box::pin(async move {
            let row = app::change_work_order(conn, &principal, id, &input, now()).await?;
            reply(200, &work_out(&row))
        })
    })
    .await
}

// ---------------------------------------------------------------- Work Items

/// Work Items.
///
/// With `order=created` (default): `created_at`, then `id`, ascending. With `order=tree`: by `work_order_id`, then
/// `path` (depth-first, children by `created_at`, `id`). Root items are returned in the Work Order shape.
#[utoipa::path(
    get, path = "/work_items", tag = "work", operation_id = "listWorkItems",
    security(("bearer" = [])), params(PageParams, WorkItemFilters),
    responses((status = 200, description = "A page of Work Items (Work Orders for root items), in the requested order", body = WorkPage), ReadErrors)
)]
pub async fn list_work_items(
    AxumState(state): AxumState<AppState>,
    Authed(p): Authed,
    page: Page,
    filters: Filters,
) -> Result<Json<Paged<WorkAny>>, ApiError> {
    read_work(&p)?;
    let order = match filters.text("order") {
        None | Some("created") => ItemOrder::Created,
        Some("tree") => ItemOrder::Tree,
        Some(_) => {
            return Err(ApiError::field(FieldError::invalid_format(
                "order",
                "order must be created or tree",
            )));
        }
    };
    let f = ItemFilter {
        floor_id: None,
        floor_revision_id: None,
        outcome_id: None,
        customer_id: None,
        ..item_filter(&filters)?
    };
    let mut conn = state.pool.acquire().await?;
    Ok(page_out(
        store::list_work_items(&mut conn, &p, &f, order, &page).await?,
    ))
}

/// One Work Item of a Floor that should have a runner, or whose runner is not yet reported stopped (ADR-0024).
#[derive(Debug, Serialize, ToSchema)]
pub struct RunOut {
    pub work_item_id: String,
    pub work_order_id: String,
    /// The Revision the Work Order runs on (any Revision of the Floor, not only its Default).
    pub floor_revision_id: String,
    pub revision_number: i32,
    pub supplying_station_id: String,
    pub station_name: String,
    /// The item's run profile; `null` when its Station has no profiles.
    pub profile: Option<String>,
    /// The harness it runs with: its profile's, else the Station's recommended profile's, else its first profile's;
    /// `null` when the Station has no profiles.
    pub harness: Option<String>,
    /// As `state` of the Work Item.
    pub state: String,
    pub wanted: WantedOut,
    /// `null` until the infrastructure reports.
    pub actual: Option<ActualOut>,
}

impl From<&RunRow> for RunOut {
    fn from(r: &RunRow) -> Self {
        RunOut {
            work_item_id: id_s(r.id),
            work_order_id: id_s(r.work_order_id),
            floor_revision_id: id_s(r.floor_revision_id),
            revision_number: r.revision_number,
            supplying_station_id: id_s(r.supplying_station_id),
            station_name: r.station_name.clone(),
            profile: r.profile.clone(),
            harness: harness_for(&r.station_profiles.0, r.profile.as_deref()).map(str::to_owned),
            state: r.state.clone(),
            wanted: wanted_out(
                &r.wanted,
                r.wanted_question_id,
                &r.wanted_reason,
                &r.held_detail,
                r.wanted_since,
                r.wanted_run,
            ),
            actual: actual_out(
                &r.actual,
                r.actual_since,
                &r.actual_waiting_for,
                &r.actual_reason,
                r.actual_crashes,
                r.actual_run,
            ),
        }
    }
}

page_schema!(RunPage, RunOut);

/// The runs list of a Floor: which of its Work Items should have a runner, and what is wanted of each.
///
/// One line per Work Item of the Floor, of any of its Revisions (Work Orders stay on the Revision they were submitted
/// to, so several may be open at once), that is not finished, or is finished and not yet reported `stopped`: every
/// item but those whose `wanted` is `stopped` and whose `actual` is `stopped` or was never reported (no
/// infrastructure was ever reported for them, so nothing is left to remove). Ordered by `created_at`, then `id`. This is the
/// one question the infrastructure that runs the Floor asks, with its own identity (ADR-0024); a Station Worker may
/// not read it.
#[utoipa::path(
    get, path = "/floors/{id}/runs", tag = "work", operation_id = "listFloorRuns",
    security(("bearer" = [])),
    params(("id" = String, Path, description = "Floor id"), PageParams),
    responses((status = 200, description = "A page of the Floor's runs, by created_at, then id", body = RunPage), ReadErrors)
)]
pub async fn list_floor_runs(
    AxumState(state): AxumState<AppState>,
    Authed(p): Authed,
    Path(id): Path<String>,
    page: Page,
) -> Result<Json<Paged<RunOut>>, ApiError> {
    let id = path_id(&id)?;
    allow(&p, &Action::Read(Read::Runs), "reading the runs of a Floor")?;
    let mut conn = state.pool.acquire().await?;
    if crate::store::floors::get_floor(&mut conn, id)
        .await?
        .is_none()
    {
        return Err(ApiError::not_found());
    }
    let rows = store::list_runs(&mut conn, &p, id, &page).await?;
    Ok(Json(Paged {
        data: rows.data.iter().map(RunOut::from).collect(),
        next_cursor: rows.next_cursor,
    }))
}

#[derive(Debug, Clone, Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct AttachmentBody {
    /// At most 200 characters.
    pub label: String,
    /// An absolute http or https URL of at most 2,048 characters. Exactly one of `url` and `file_sha256`.
    pub url: Option<String>,
    /// The sha256 of a File uploaded to the Floor of the Work Order. Exactly one of `url` and `file_sha256`.
    pub file_sha256: Option<String>,
}

fn attachments_in(a: &Option<Vec<AttachmentBody>>) -> Vec<AttachmentIn> {
    a.iter()
        .flatten()
        .map(|a| AttachmentIn {
            label: a.label.clone(),
            url: a.url.clone(),
            file_sha256: a.file_sha256.clone(),
        })
        .collect()
}

#[derive(Debug, Clone, Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct CreateWorkItemBody {
    pub parent_id: String,
    pub supplying_station_id: String,
    /// At most 1,000 characters.
    pub title: String,
    /// At most 100,000 characters.
    pub request: String,
    pub acceptance: Option<String>,
    #[schema(value_type = String)]
    pub budget_nano: Nano,
    /// Work Items of the same Work Order that the creating Station requested.
    pub verifies_ids: Option<Vec<String>>,
    /// At most 100.
    pub attachments: Option<Vec<AttachmentBody>>,
    /// A run profile of the supplying Station. Default: its recommended profile, none when it has none.
    pub profile: Option<String>,
}

/// Create a child Work Item (T2).
///
/// By the Station Worker of the parent's supplying Station, while the parent is `in_handoff`, `pushed_back` or
/// `in_work` and that Station Sends To the child's supplying Station. The child is `in_handoff`.
#[utoipa::path(
    post, path = "/work_items", tag = "work", operation_id = "createWorkItem",
    security(("bearer" = [])),
    params(("Idempotency-Key" = String, Header, description = IDEMPOTENCY_KEY_DOC)),
    request_body = CreateWorkItemBody,
    responses((status = 201, description = "The Work Item created", body = WorkItemOut), WriteErrors)
)]
pub async fn create_work_item(
    AxumState(state): AxumState<AppState>,
    Authed(p): Authed,
    key: IdempotencyKey,
    Json(body): Json<CreateWorkItemBody>,
) -> Result<IdempotentReply, ApiError> {
    let verifies = body
        .verifies_ids
        .iter()
        .flatten()
        .enumerate()
        .map(|(i, s)| ref_id(&format!("/verifies_ids/{i}"), s))
        .collect::<Result<Vec<_>, _>>()?;
    let input = CreateChildIn {
        parent_id: ref_id("/parent_id", &body.parent_id)?,
        supplying_station_id: ref_id("/supplying_station_id", &body.supplying_station_id)?,
        title: body.title.clone(),
        request: body.request.clone(),
        acceptance: body.acceptance.clone(),
        budget_nano: body.budget_nano.0,
        verifies_ids: verifies,
        attachments: attachments_in(&body.attachments),
        profile: body.profile.clone(),
    };
    let principal = p.clone();
    write(&state, &p, key, "POST", "/work_items", &body, move |conn| {
        let (principal, input) = (principal.clone(), input.clone());
        Box::pin(async move {
            let row = app::create_child(conn, &principal, &input, now()).await?;
            reply(201, &work_out(&row))
        })
    })
    .await
}

/// A Work Item (a Work Order, in its shape, for a root item).
///
/// A Station Worker reads the root item of any Work Order it may read an item of.
#[utoipa::path(
    get, path = "/work_items/{id}", tag = "work", operation_id = "getWorkItem",
    security(("bearer" = [])),
    params(("id" = String, Path, description = ID_PARAM)),
    responses((status = 200, description = "The Work Item", body = WorkAny), ReadErrors)
)]
pub async fn get_work_item(
    AxumState(state): AxumState<AppState>,
    Authed(p): Authed,
    Path(id): Path<String>,
) -> Result<Json<WorkAny>, ApiError> {
    read_work(&p)?;
    let mut conn = state.pool.acquire().await?;
    let id = path_id(&id)?;
    let row = match store::get_visible(&mut conn, &p, id).await? {
        Some(row) => row,
        None => store::get_readable_work_order(&mut conn, &p, id)
            .await?
            .ok_or_else(ApiError::not_found)?,
    };
    Ok(Json(work_out(&row)))
}

#[derive(Debug, Clone, Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct ChangeWorkItemBody {
    /// A run profile of the supplying Station; `null` is refused.
    #[serde(default, skip_serializing_if = "Patch::is_absent")]
    #[schema(value_type = Option<String>)]
    pub profile: Patch<String>,
}

/// Change a Work Item's run profile.
///
/// By the item's customer: the customer Station's Worker for a child, a User or Service Account with role member
/// or higher for a Work Order. Allowed in every State but `accepted` and `cancelled`. A change writes a `profile_changed` History
/// Event with the old and new profile; the same profile again changes nothing.
#[utoipa::path(
    patch, path = "/work_items/{id}", tag = "work", operation_id = "changeWorkItem",
    security(("bearer" = [])),
    params(("id" = String, Path, description = ID_PARAM),
           ("Idempotency-Key" = String, Header, description = IDEMPOTENCY_KEY_DOC)),
    request_body = ChangeWorkItemBody,
    responses((status = 200, description = "The Work Item changed", body = WorkAny), WriteErrors)
)]
pub async fn change_work_item(
    AxumState(state): AxumState<AppState>,
    Authed(p): Authed,
    key: IdempotencyKey,
    Path(id): Path<String>,
    Json(body): Json<ChangeWorkItemBody>,
) -> Result<IdempotentReply, ApiError> {
    let id = path_id(&id)?;
    let principal = p.clone();
    let b = body.clone();
    write(
        &state,
        &p,
        key,
        "PATCH",
        &format!("/work_items/{id}"),
        &body,
        move |conn| {
            let (principal, b) = (principal.clone(), b.clone());
            Box::pin(async move {
                let profile = b
                    .profile
                    .required("/profile", "profile")
                    .map_err(ApiError::field)?
                    .ok_or_else(|| ApiError::field(FieldError::required("/profile", "profile")))?;
                let row = app::change_profile(conn, &principal, id, &profile, now()).await?;
                reply(200, &work_out(&row))
            })
        },
    )
    .await
}

#[derive(Debug, Clone, Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct CursorBody {
    /// Where the cursor is now.
    pub from: i64,
    /// Where it moves to: not before `from`, and at most the latest History seq of the Work Order the Station may
    /// read.
    pub to: i64,
}

/// Move a Work Item's cursor.
///
/// By a Worker of the item's supplying Station. A compare-and-set: refused with 409 `conflict` when the cursor is not
/// at `from`, and a success that changes nothing when it is already at `to`. A move writes a `cursor_moved` History
/// Event with `from` and `to`.
#[utoipa::path(
    put, path = "/work_items/{id}/cursor", tag = "work", operation_id = "moveCursor",
    security(("bearer" = [])),
    params(("id" = String, Path, description = ID_PARAM),
           ("Idempotency-Key" = String, Header, description = IDEMPOTENCY_KEY_DOC)),
    request_body = CursorBody,
    responses((status = 200, description = "The Work Item with its cursor at `to`", body = WorkAny), WriteErrors)
)]
pub async fn move_cursor(
    AxumState(state): AxumState<AppState>,
    Authed(p): Authed,
    key: IdempotencyKey,
    Path(id): Path<String>,
    Json(body): Json<CursorBody>,
) -> Result<IdempotentReply, ApiError> {
    let id = path_id(&id)?;
    let principal = p.clone();
    let (from, to) = (body.from, body.to);
    write(
        &state,
        &p,
        key,
        "PUT",
        &format!("/work_items/{id}/cursor"),
        &body,
        move |conn| {
            let principal = principal.clone();
            Box::pin(async move {
                let row = app::move_cursor(conn, &principal, id, from, to, now()).await?;
                reply(200, &work_out(&row))
            })
        },
    )
    .await
}

#[derive(Debug, Clone, Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct ActualBody {
    /// `running`, `waiting`, `suspended`, `stopped` or `crashed`. `idle`, the old name of `suspended`, is accepted
    /// for one release and stored as `suspended`.
    pub value: String,
    /// What the item waits for (at most 200 characters), such as `worker`: required with `waiting`, refused
    /// otherwise.
    #[serde(default)]
    pub waiting_for: Option<String>,
    /// Free text, such as why it crashed; at most 2,000 characters.
    #[serde(default)]
    pub reason: Option<String>,
    /// Crashes in a row (at least 0); left as it is when absent.
    #[serde(default)]
    pub crashes: Option<i64>,
    /// The generation of the actor (at least 0): the operator sends the previous one plus one with each `running`
    /// it reports on a start or a wake. Left as it is when absent. A session report for an older run is refused.
    #[serde(default)]
    pub run: Option<i64>,
}

/// Report what actually happens to a Work Item.
///
/// By the Service Account granted the item's Floor to run it (scope `runs:report`, ADR-0024), or, for one release,
/// by a Worker of the item's supplying Station (scope `work`): the infrastructure that runs the Station says what it
/// does for the item, while it converges on `wanted` (ADR-0022). History names the account that reported. A grant
/// of another Floor, a grant to serve, and a token without `runs:report` are `403`. Allowed in every State, and Matara enforces nothing
/// from it. A report that differs from the item's `actual` in `value`, `waiting_for`, `reason`, or in `crashes` or
/// `run` when it carries them, replaces it and writes an `actual_changed` History Event (`old`, `new`, `waiting_for`,
/// `reason`, and `crashes` and `run` when reported); the same report again is a success that changes nothing.
#[utoipa::path(
    put, path = "/work_items/{id}/actual", tag = "work", operation_id = "reportActual",
    security(("bearer" = [])),
    params(("id" = String, Path, description = ID_PARAM),
           ("Idempotency-Key" = String, Header, description = IDEMPOTENCY_KEY_DOC)),
    request_body = ActualBody,
    responses((status = 200, description = "The Work Item with its `actual` as reported", body = WorkAny), WriteErrors)
)]
pub async fn report_actual(
    AxumState(state): AxumState<AppState>,
    Authed(p): Authed,
    key: IdempotencyKey,
    Path(id): Path<String>,
    Json(body): Json<ActualBody>,
) -> Result<IdempotentReply, ApiError> {
    let id = path_id(&id)?;
    let principal = p.clone();
    let input = run::ActualIn {
        value: body.value.clone(),
        waiting_for: body.waiting_for.clone(),
        reason: body.reason.clone(),
        crashes: body.crashes,
        run: body.run,
    };
    write(
        &state,
        &p,
        key,
        "PUT",
        &format!("/work_items/{id}/actual"),
        &body,
        move |conn| {
            let (principal, input) = (principal.clone(), input.clone());
            Box::pin(async move {
                let row = run::report_actual(conn, &principal, id, &input, now()).await?;
                reply(200, &work_out(&row))
            })
        },
    )
    .await
}

#[derive(Debug, Clone, Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct SessionBody {
    /// `working`, `idle`, `waiting`, `retrying` or `gave_up`.
    pub status: String,
    /// What the session waits for (at most 200 characters), such as `model_account`: required with `waiting`,
    /// refused otherwise.
    #[serde(default)]
    pub waiting_for: Option<String>,
    /// RFC 3339 time at which a turn is taken again: required with `retrying`, optional with `waiting` (leave it out
    /// when it waits for an event), refused otherwise. A time in the past is accepted as given.
    #[serde(default)]
    pub until: Option<String>,
    /// Free text, such as the error's first line; at most 2,000 characters. Required with `gave_up`, refused with
    /// `working`, optional otherwise.
    #[serde(default)]
    pub reason: Option<String>,
    /// `retrying` only (required there): the number of this try (at least 1) and of tries allowed (at least `retry`).
    #[serde(default)]
    pub retry: Option<i64>,
    #[serde(default)]
    pub retries: Option<i64>,
    /// The turn the report is about (at least 1).
    #[serde(default)]
    pub turn: Option<i64>,
    /// The `actual.run` the runner learned when it started or woke (at least 0). A report for a run older than the
    /// item's `actual.run` is refused with `409`; one without a `run` is taken as it is.
    #[serde(default)]
    pub run: Option<i64>,
}

/// Report the session of a Work Item.
///
/// By a Worker of the item's supplying Station (scope `work`): the runner says what it does with the item (ADR-0023).
/// Allowed in every State, and Matara enforces nothing from it. A report that differs from the item's `session` in
/// any field replaces it, sets `since` to Matara's clock and writes a `session_changed` History Event (`old`, `new`,
/// `waiting_for`, `until`, `reason`, `retry`, `retries`, `turn`, `run`); the same report again is a success that
/// changes nothing and keeps `since`. A report whose `run` is lower than the item's `actual.run` is refused with
/// `409`.
#[utoipa::path(
    put, path = "/work_items/{id}/session", tag = "work", operation_id = "reportSession",
    security(("bearer" = [])),
    params(("id" = String, Path, description = ID_PARAM),
           ("Idempotency-Key" = String, Header, description = IDEMPOTENCY_KEY_DOC)),
    request_body = SessionBody,
    responses((status = 200, description = "The Work Item with its `session` as reported", body = WorkAny), WriteErrors)
)]
pub async fn report_session(
    AxumState(state): AxumState<AppState>,
    Authed(p): Authed,
    key: IdempotencyKey,
    Path(id): Path<String>,
    Json(body): Json<SessionBody>,
) -> Result<IdempotentReply, ApiError> {
    let id = path_id(&id)?;
    let principal = p.clone();
    let input = run::SessionIn {
        status: body.status.clone(),
        waiting_for: body.waiting_for.clone(),
        until: body.until.clone(),
        reason: body.reason.clone(),
        retry: body.retry,
        retries: body.retries,
        turn: body.turn,
        run: body.run,
    };
    write(
        &state,
        &p,
        key,
        "PUT",
        &format!("/work_items/{id}/session"),
        &body,
        move |conn| {
            let (principal, input) = (principal.clone(), input.clone());
            Box::pin(async move {
                let row = run::report_session(conn, &principal, id, &input, now()).await?;
                reply(200, &work_out(&row))
            })
        },
    )
    .await
}

#[derive(Debug, Clone, Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct CommitBody {
    /// The supplier's understanding of the Work Item; at most 100,000 characters.
    #[serde(default)]
    pub understanding: String,
}

/// Commit to a Work Item in handoff.
///
/// By the supplying Station's Worker, while `in_handoff`. The item goes to `in_work`; the customer does not
/// acknowledge it.
#[utoipa::path(
    post, path = "/work_items/{id}/commit", tag = "work", operation_id = "commitWorkItem",
    security(("bearer" = [])),
    params(("id" = String, Path, description = ID_PARAM),
           ("Idempotency-Key" = String, Header, description = IDEMPOTENCY_KEY_DOC)),
    request_body = CommitBody,
    responses((status = 200, description = "The Work Item committed to", body = WorkAny), WriteErrors)
)]
pub async fn commit_work_item(
    AxumState(state): AxumState<AppState>,
    Authed(p): Authed,
    key: IdempotencyKey,
    Path(id): Path<String>,
    Json(body): Json<CommitBody>,
) -> Result<IdempotentReply, ApiError> {
    let id = path_id(&id)?;
    let text = body.understanding.clone();
    let principal = p.clone();
    write(
        &state,
        &p,
        key,
        "POST",
        &format!("/work_items/{id}/commit"),
        &body,
        move |conn| {
            let (principal, text) = (principal.clone(), text.clone());
            Box::pin(async move {
                let row = app::commit(conn, &principal, id, &text, now()).await?;
                reply(200, &work_out(&row))
            })
        },
    )
    .await
}

#[derive(Debug, Clone, Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct PushBackBody {
    /// Why the supplier does not commit as it is; at most 100,000 characters.
    #[serde(default)]
    pub reasons: String,
}

/// Push back on a Work Item in handoff.
///
/// By the supplying Station's Worker, while `in_handoff` and fewer than `handoff_rounds` push backs were made since
/// handoff started (else 409 `invalid_state`: it must commit). The item goes to `pushed_back` until its customer
/// replies with `amend`.
#[utoipa::path(
    post, path = "/work_items/{id}/push_back", tag = "work", operation_id = "pushBackWorkItem",
    security(("bearer" = [])),
    params(("id" = String, Path, description = ID_PARAM),
           ("Idempotency-Key" = String, Header, description = IDEMPOTENCY_KEY_DOC)),
    request_body = PushBackBody,
    responses((status = 200, description = "The Work Item pushed back on", body = WorkAny), WriteErrors)
)]
pub async fn push_back_work_item(
    AxumState(state): AxumState<AppState>,
    Authed(p): Authed,
    key: IdempotencyKey,
    Path(id): Path<String>,
    Json(body): Json<PushBackBody>,
) -> Result<IdempotentReply, ApiError> {
    let id = path_id(&id)?;
    let text = body.reasons.clone();
    let principal = p.clone();
    write(
        &state,
        &p,
        key,
        "POST",
        &format!("/work_items/{id}/push_back"),
        &body,
        move |conn| {
            let (principal, text) = (principal.clone(), text.clone());
            Box::pin(async move {
                let row = app::push_back(conn, &principal, id, &text, now()).await?;
                reply(200, &work_out(&row))
            })
        },
    )
    .await
}

#[derive(Debug, Clone, Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct AmendBody {
    /// The customer's reply; at most 100,000 characters.
    #[serde(default)]
    pub reply: String,
    /// A new title; absent keeps it.
    pub title: Option<String>,
    /// A new request; absent keeps it.
    pub request: Option<String>,
    /// A new acceptance; absent keeps it.
    pub acceptance: Option<String>,
}

/// Amend a Work Item, or keep it as it is, with a reply.
///
/// By the customer: the customer Station's Worker for a child, a User or Service Account with role member or
/// higher for a Work Order. While `pushed_back` it is the reply to the push back: the item goes back to
/// `in_handoff`. While `in_work` or `paused` the item goes back to `in_handoff` with `push_back_round` 0. Refused
/// with 409 `invalid_state` in any other State.
#[utoipa::path(
    post, path = "/work_items/{id}/amend", tag = "work", operation_id = "amendWorkItem",
    security(("bearer" = [])),
    params(("id" = String, Path, description = ID_PARAM),
           ("Idempotency-Key" = String, Header, description = IDEMPOTENCY_KEY_DOC)),
    request_body = AmendBody,
    responses((status = 200, description = "The Work Item amended", body = WorkAny), WriteErrors)
)]
pub async fn amend_work_item(
    AxumState(state): AxumState<AppState>,
    Authed(p): Authed,
    key: IdempotencyKey,
    Path(id): Path<String>,
    Json(body): Json<AmendBody>,
) -> Result<IdempotentReply, ApiError> {
    amend_cmd(&state, &p, key, Channel::Rest, path_id(&id)?, body).await
}

pub async fn amend_cmd(
    state: &AppState,
    p: &Principal,
    key: IdempotencyKey,
    ch: Channel,
    id: Uuid,
    body: AmendBody,
) -> Result<IdempotentReply, ApiError> {
    let input = app::AmendIn {
        reply: body.reply.clone(),
        title: body.title.clone(),
        request: body.request.clone(),
        acceptance: body.acceptance.clone(),
    };
    let principal = p.clone();
    let (method, route) = ch.route(
        "POST",
        format!("/work_items/{id}/amend"),
        &format!("amend {id}"),
    );
    write(state, p, key, method, &route, &body, move |conn| {
        let (principal, input) = (principal.clone(), input.clone());
        Box::pin(async move {
            let row = app::amend(conn, &principal, id, &input, now()).await?;
            reply(200, &work_out(&row))
        })
    })
    .await
}

#[derive(Debug, Clone, Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct ReturnBody {
    /// At most 100,000 characters.
    #[serde(default)]
    pub result: String,
    /// At most 100.
    pub attachments: Option<Vec<AttachmentBody>>,
}

/// Return a Work Item with a result (T4).
///
/// By the supplying Station's Worker, while `in_work`; the item goes to `in_review`.
#[utoipa::path(
    post, path = "/work_items/{id}/return", tag = "work", operation_id = "returnWorkItem",
    security(("bearer" = [])),
    params(("id" = String, Path, description = ID_PARAM),
           ("Idempotency-Key" = String, Header, description = IDEMPOTENCY_KEY_DOC)),
    request_body = ReturnBody,
    responses((status = 200, description = "The Work Item returned", body = WorkAny), WriteErrors)
)]
pub async fn return_work_item(
    AxumState(state): AxumState<AppState>,
    Authed(p): Authed,
    key: IdempotencyKey,
    Path(id): Path<String>,
    Json(body): Json<ReturnBody>,
) -> Result<IdempotentReply, ApiError> {
    let id = path_id(&id)?;
    let atts = attachments_in(&body.attachments);
    let result = body.result.clone();
    let principal = p.clone();
    write(
        &state,
        &p,
        key,
        "POST",
        &format!("/work_items/{id}/return"),
        &body,
        move |conn| {
            let (principal, atts, result) = (principal.clone(), atts.clone(), result.clone());
            Box::pin(async move {
                let row = app::return_item(conn, &principal, id, &result, &atts, now()).await?;
                reply(200, &work_out(&row))
            })
        },
    )
    .await
}

#[derive(Debug, Clone, Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct EmptyBody {}

/// Accept a Work Item (T5).
///
/// The customer Station's Worker accepts a child; a User or Service Account with role member or higher accepts a
/// Work Order. The body MAY be absent or `{}`.
#[utoipa::path(
    post, path = "/work_items/{id}/accept", tag = "work", operation_id = "acceptWorkItem",
    security(("bearer" = [])),
    params(("id" = String, Path, description = ID_PARAM),
           ("Idempotency-Key" = String, Header, description = IDEMPOTENCY_KEY_DOC)),
    request_body(content = Option<EmptyBody>, content_type = "application/json"),
    responses((status = 200, description = "The Work Item accepted", body = WorkAny), WriteErrors)
)]
pub async fn accept_work_item(
    AxumState(state): AxumState<AppState>,
    Authed(p): Authed,
    key: IdempotencyKey,
    Path(id): Path<String>,
    body: Bytes,
) -> Result<IdempotentReply, ApiError> {
    let id = path_id(&id)?;
    if !body.is_empty() {
        parse_json::<EmptyBody>(&body)?;
    }
    accept_cmd(&state, &p, key, Channel::Rest, id).await
}

pub async fn accept_cmd(
    state: &AppState,
    p: &Principal,
    key: IdempotencyKey,
    ch: Channel,
    id: Uuid,
) -> Result<IdempotentReply, ApiError> {
    let principal = p.clone();
    let (method, route) = ch.route(
        "POST",
        format!("/work_items/{id}/accept"),
        &format!("accept {id}"),
    );
    write(state, p, key, method, &route, &json!({}), move |conn| {
        let principal = principal.clone();
        Box::pin(async move {
            let row = app::accept(conn, &principal, id, now()).await?;
            reply(200, &work_out(&row))
        })
    })
    .await
}

#[derive(Debug, Clone, Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct RejectBody {
    /// At most 100,000 characters.
    #[serde(default)]
    pub reason: String,
}

/// Reject a Work Item (T6).
///
/// Writes a Rejection and puts the item back `in_work` with the next attempt.
#[utoipa::path(
    post, path = "/work_items/{id}/reject", tag = "work", operation_id = "rejectWorkItem",
    security(("bearer" = [])),
    params(("id" = String, Path, description = ID_PARAM),
           ("Idempotency-Key" = String, Header, description = IDEMPOTENCY_KEY_DOC)),
    request_body = RejectBody,
    responses((status = 200, description = "The Work Item rejected", body = WorkAny), WriteErrors)
)]
pub async fn reject_work_item(
    AxumState(state): AxumState<AppState>,
    Authed(p): Authed,
    key: IdempotencyKey,
    Path(id): Path<String>,
    Json(body): Json<RejectBody>,
) -> Result<IdempotentReply, ApiError> {
    reject_cmd(&state, &p, key, Channel::Rest, path_id(&id)?, body).await
}

pub async fn reject_cmd(
    state: &AppState,
    p: &Principal,
    key: IdempotencyKey,
    ch: Channel,
    id: Uuid,
    body: RejectBody,
) -> Result<IdempotentReply, ApiError> {
    let reason = body.reason.clone();
    let principal = p.clone();
    let (method, route) = ch.route(
        "POST",
        format!("/work_items/{id}/reject"),
        &format!("reject {id}"),
    );
    write(state, p, key, method, &route, &body, move |conn| {
        let (principal, reason) = (principal.clone(), reason.clone());
        Box::pin(async move {
            let row = app::reject(conn, &principal, id, &reason, now()).await?;
            reply(200, &work_out(&row))
        })
    })
    .await
}

#[derive(Debug, Clone, Default, Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct CancelBody {
    /// Why, for whoever worked on it. Optional; at most 100,000 characters.
    #[serde(default)]
    pub reason: Option<String>,
}

/// Cancel a Work Item.
///
/// By the customer: the customer Station's Worker cancels a child; a User or Service Account with role member
/// or higher cancels a Work Order. Allowed in every State but `accepted` and `cancelled` (then 409
/// `invalid_state`). The body MAY be absent or `{}`.
///
/// The item and every item below it that is not `accepted` or `cancelled` becomes `cancelled`, which is final:
/// no commit, push back, amend, return, accept, reject, child, Question, Repository, Budget or profile change
/// after it. Their open Questions close. Budgets and reported spend stay as they are, and spend may still be
/// reported on a cancelled item, for what its Station used before it stopped.
///
/// History: one `cancelled {reason, cancelled_with}` per cancelled item, the item of this call first;
/// `cancelled_with` is the id of that item. Then `question_closed {reason: "cancelled"}`.
#[utoipa::path(
    post, path = "/work_items/{id}/cancel", tag = "work", operation_id = "cancelWorkItem",
    security(("bearer" = [])),
    params(("id" = String, Path, description = ID_PARAM),
           ("Idempotency-Key" = String, Header, description = IDEMPOTENCY_KEY_DOC)),
    request_body(content = Option<CancelBody>, content_type = "application/json"),
    responses((status = 200, description = "The Work Item cancelled", body = WorkAny), WriteErrors)
)]
pub async fn cancel_work_item(
    AxumState(state): AxumState<AppState>,
    Authed(p): Authed,
    key: IdempotencyKey,
    Path(id): Path<String>,
    body: Bytes,
) -> Result<IdempotentReply, ApiError> {
    let id = path_id(&id)?;
    let body = if body.is_empty() {
        CancelBody::default()
    } else {
        parse_json::<CancelBody>(&body)?
    };
    cancel_cmd(&state, &p, key, Channel::Rest, id, body).await
}

pub async fn cancel_cmd(
    state: &AppState,
    p: &Principal,
    key: IdempotencyKey,
    ch: Channel,
    id: Uuid,
    body: CancelBody,
) -> Result<IdempotentReply, ApiError> {
    let reason = body.reason.clone();
    let principal = p.clone();
    let (method, route) = ch.route(
        "POST",
        format!("/work_items/{id}/cancel"),
        &format!("cancel {id}"),
    );
    write(state, p, key, method, &route, &body, move |conn| {
        let (principal, reason) = (principal.clone(), reason.clone());
        Box::pin(async move {
            let row = app::cancel(conn, &principal, id, reason.as_deref(), now()).await?;
            reply(200, &work_out(&row))
        })
    })
    .await
}

#[derive(Debug, Clone, Default, Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct RetryBody {
    /// Why the customer asks again, for whoever reads History. Optional; at most 100,000 characters.
    #[serde(default)]
    pub reason: Option<String>,
}

/// Ask for a held Work Item to be started again.
///
/// A Work Item is held (`wanted` `idle` with `reason` `held_gave_up` or `held_crashes`) when the runner of its
/// supplying Station gave up on it, or its actor crashed 3 times in a row (ADR-0023). It stays held, whatever else
/// happens (an answered Question, a new message, time), until its customer calls this, or amends, rejects or
/// cancels it. By the customer, as for cancel: the customer Station's Worker for a child, a User or Service
/// Account with role member or higher for a Work Order; an Owner may also retry a child. The body MAY be absent or
/// `{}`.
///
/// `409 conflict` when the item is not held, `409 invalid_state` unless it is `in_handoff` or `in_work`. The hold
/// clears for good: `wanted` is `running` again until the runner gives up again, or 3 more crashes in a row come
/// after this call. History: `retried {held, held_detail, reason}`, then `wanted_changed`.
#[utoipa::path(
    post, path = "/work_items/{id}/retry", tag = "work", operation_id = "retryWorkItem",
    security(("bearer" = [])),
    params(("id" = String, Path, description = ID_PARAM),
           ("Idempotency-Key" = String, Header, description = IDEMPOTENCY_KEY_DOC)),
    request_body(content = Option<RetryBody>, content_type = "application/json"),
    responses((status = 200, description = "The Work Item, no longer held", body = WorkAny), WriteErrors)
)]
pub async fn retry_work_item(
    AxumState(state): AxumState<AppState>,
    Authed(p): Authed,
    key: IdempotencyKey,
    Path(id): Path<String>,
    body: Bytes,
) -> Result<IdempotentReply, ApiError> {
    let id = path_id(&id)?;
    let body = if body.is_empty() {
        RetryBody::default()
    } else {
        parse_json::<RetryBody>(&body)?
    };
    let reason = body.reason.clone();
    let principal = p.clone();
    write(
        &state,
        &p,
        key,
        "POST",
        &format!("/work_items/{id}/retry"),
        &body,
        move |conn| {
            let (principal, reason) = (principal.clone(), reason.clone());
            Box::pin(async move {
                let row = run::retry(conn, &principal, id, reason.as_deref(), now()).await?;
                reply(200, &work_out(&row))
            })
        },
    )
    .await
}

#[derive(Debug, Clone, Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct BudgetBody {
    /// Positive or negative, not 0; the new Budget MUST stay greater than 0 and within 64 bits.
    #[schema(value_type = String)]
    pub delta_nano: Nano,
}

/// Change a Work Item's Budget.
///
/// Refused with 409 `invalid_state` once accepted or cancelled, or if the new Budget would not be greater than 0. May pause or
/// resume the item.
#[utoipa::path(
    post, path = "/work_items/{id}/budget_changes", tag = "work", operation_id = "changeBudget",
    security(("bearer" = [])),
    params(("id" = String, Path, description = ID_PARAM),
           ("Idempotency-Key" = String, Header, description = IDEMPOTENCY_KEY_DOC)),
    request_body = BudgetBody,
    responses((status = 200, description = "The Work Item with its new Budget", body = WorkAny), WriteErrors)
)]
pub async fn change_budget(
    AxumState(state): AxumState<AppState>,
    Authed(p): Authed,
    key: IdempotencyKey,
    Path(id): Path<String>,
    Json(body): Json<BudgetBody>,
) -> Result<IdempotentReply, ApiError> {
    change_budget_cmd(&state, &p, key, Channel::Rest, path_id(&id)?, body).await
}

pub async fn change_budget_cmd(
    state: &AppState,
    p: &Principal,
    key: IdempotencyKey,
    ch: Channel,
    id: Uuid,
    body: BudgetBody,
) -> Result<IdempotentReply, ApiError> {
    let delta = body.delta_nano.0;
    let principal = p.clone();
    let (method, route) = ch.route(
        "POST",
        format!("/work_items/{id}/budget_changes"),
        &format!("change_budget {id}"),
    );
    write(state, p, key, method, &route, &body, move |conn| {
        let principal = principal.clone();
        Box::pin(async move {
            let row = app::change_budget(conn, &principal, id, delta, now()).await?;
            reply(200, &work_out(&row))
        })
    })
    .await
}

// ---------------------------------------------------------------- Rejections, Attachments, Spend

fn item_id_filter(f: &Filters) -> Result<Option<Uuid>, ApiError> {
    f.id("work_item_id")
}

/// Rejections.
///
/// Ordered by `at`, then `id`.
#[utoipa::path(
    get, path = "/rejections", tag = "work", operation_id = "listRejections",
    security(("bearer" = [])), params(PageParams, ItemIdFilter),
    responses((status = 200, description = "A page of Rejections, ordered by at, then id", body = RejectionPage), ReadErrors)
)]
pub async fn list_rejections(
    AxumState(state): AxumState<AppState>,
    Authed(p): Authed,
    page: Page,
    filters: Filters,
) -> Result<Json<Paged<RejectionOut>>, ApiError> {
    read_work(&p)?;
    let mut conn = state.pool.acquire().await?;
    let rows = store::list_rejections(&mut conn, &p, item_id_filter(&filters)?, &page).await?;
    Ok(Json(Paged {
        data: rows.data.into_iter().map(Into::into).collect(),
        next_cursor: rows.next_cursor,
    }))
}

/// Attachments.
///
/// Ordered by `created_at`, then position in the call that created them, then `id`.
#[utoipa::path(
    get, path = "/attachments", tag = "work", operation_id = "listAttachments",
    security(("bearer" = [])), params(PageParams, ItemIdFilter),
    responses((status = 200, description = "A page of Attachments, ordered by created_at, ordinal, id", body = AttachmentPage), ReadErrors)
)]
pub async fn list_attachments(
    AxumState(state): AxumState<AppState>,
    Authed(p): Authed,
    page: Page,
    filters: Filters,
) -> Result<Json<Paged<AttachmentOut>>, ApiError> {
    read_work(&p)?;
    let mut conn = state.pool.acquire().await?;
    let rows = store::list_attachments(&mut conn, &p, item_id_filter(&filters)?, &page).await?;
    Ok(Json(Paged {
        data: rows.data.into_iter().map(Into::into).collect(),
        next_cursor: rows.next_cursor,
    }))
}

/// Spend Reports.
///
/// Ordered by `at`, then `id`.
#[utoipa::path(
    get, path = "/spend_reports", tag = "work", operation_id = "listSpendReports",
    security(("bearer" = [])), params(PageParams, ItemIdFilter),
    responses((status = 200, description = "A page of Spend Reports, ordered by at, then id", body = SpendReportPage), ReadErrors)
)]
pub async fn list_spend_reports(
    AxumState(state): AxumState<AppState>,
    Authed(p): Authed,
    page: Page,
    filters: Filters,
) -> Result<Json<Paged<SpendReportOut>>, ApiError> {
    read_work(&p)?;
    let mut conn = state.pool.acquire().await?;
    let rows = store::list_spend_reports(&mut conn, &p, item_id_filter(&filters)?, &page).await?;
    Ok(Json(Paged {
        data: rows.data.into_iter().map(Into::into).collect(),
        next_cursor: rows.next_cursor,
    }))
}

#[derive(Debug, Clone, Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct SpendBody {
    pub work_item_id: String,
    /// Greater than 0; a digit string or JSON integer.
    #[schema(value_type = String)]
    pub amount_nano: Nano,
    /// The tokens the spend is of, each 0 or more; kept with the report and shown as given. A negative count is not
    /// kept (`null`); the report is never refused for it.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub input_tokens: Option<i64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub output_tokens: Option<i64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub cache_read_tokens: Option<i64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub cache_write_tokens: Option<i64>,
    /// The model the tokens are of; kept up to 200 characters, `null` when empty.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub model: Option<String>,
}

/// Report Spend.
///
/// By the Station Worker of the supplying Station, in any State. Adds to the item's own spend and to the
/// spent of the item and every ancestor; refused (422 `out_of_range`) if a sum would leave the 64-bit range. May
/// pause the item and its ancestors. The token counts and the model are kept as given (a bad one is dropped, never refused) and change no sum.
#[utoipa::path(
    post, path = "/spend_reports", tag = "work", operation_id = "reportSpend",
    security(("bearer" = [])),
    params(("Idempotency-Key" = String, Header, description = IDEMPOTENCY_KEY_DOC)),
    request_body = SpendBody,
    responses((status = 201, description = "The Spend Report recorded", body = SpendReportOut), WriteErrors)
)]
pub async fn report_spend(
    AxumState(state): AxumState<AppState>,
    Authed(p): Authed,
    key: IdempotencyKey,
    Json(body): Json<SpendBody>,
) -> Result<IdempotentReply, ApiError> {
    let item = ref_id("/work_item_id", &body.work_item_id)?;
    let amount = body.amount_nano.0;
    let usage = store::SpendUsage {
        input_tokens: body.input_tokens,
        output_tokens: body.output_tokens,
        cache_read_tokens: body.cache_read_tokens,
        cache_write_tokens: body.cache_write_tokens,
        model: body.model.clone(),
    };
    let principal = p.clone();
    write(
        &state,
        &p,
        key,
        "POST",
        "/spend_reports",
        &body,
        move |conn| {
            let (principal, usage) = (principal.clone(), usage.clone());
            Box::pin(async move {
                let row = app::report_spend(conn, &principal, item, amount, &usage, now()).await?;
                reply(201, &SpendReportOut::from(row))
            })
        },
    )
    .await
}

// ---------------------------------------------------------------- Transcripts

#[derive(Debug, Clone, Deserialize, Serialize, ToSchema)]
#[serde(deny_unknown_fields)]
pub struct TranscriptPartBody {
    /// The turn of the session that just ended, from 0.
    pub turn: i64,
    /// Whole JSON lines, each ending with a newline; 1 to 1,048,576 bytes.
    pub jsonl: String,
}

#[derive(Debug, Serialize, ToSchema)]
pub struct TranscriptPartOut {
    /// Always `transcript_part`.
    pub kind: &'static str,
    /// The part's place in the transcript, increasing.
    pub seq: i64,
    pub work_item_id: String,
    /// The item's attempt when the part came.
    pub attempt: i32,
    pub turn: i32,
    /// Bytes of `jsonl`.
    pub size: usize,
    pub created_at: String,
}

/// Add to a Work Item's transcript.
///
/// By a Worker of the item's supplying Station (scope `work`), in any State: its runner sends the JSON lines of the
/// session at the end of each turn. They are kept as sent and read back with `getTranscript`. Writes no History
/// Event. Query: `attempt`, the attempt the runner runs for (the item's when missing or not yet reached); `file`
/// and `from`, a file id and the byte offset of the part in that file: a part of the same place is kept once
/// and answered again with the one kept. Past 64 MB a `cut` line is kept once and later parts are answered 201 with
/// `seq` 0 and are dropped.
#[utoipa::path(
    post, path = "/work_items/{id}/transcript_parts", tag = "work", operation_id = "keepTranscript",
    security(("bearer" = [])),
    params(("id" = String, Path, description = ID_PARAM),
           ("Idempotency-Key" = String, Header, description = IDEMPOTENCY_KEY_DOC),
           TranscriptOriginQuery),
    request_body = TranscriptPartBody,
    responses((status = 201, description = "The part kept", body = TranscriptPartOut), WriteErrors)
)]
pub async fn keep_transcript(
    AxumState(state): AxumState<AppState>,
    Authed(p): Authed,
    key: IdempotencyKey,
    Path(id): Path<String>,
    filters: Filters,
    Json(body): Json<TranscriptPartBody>,
) -> Result<IdempotentReply, ApiError> {
    let id = path_id(&id)?;
    let int = |name: &str| -> Result<Option<i64>, ApiError> {
        filters
            .text(name)
            .map(|v| {
                v.parse::<i64>().map_err(|_| {
                    ApiError::field(FieldError::invalid_format(
                        name,
                        format!("{name} must be a whole number"),
                    ))
                })
            })
            .transpose()
    };
    let origin = app::TranscriptOrigin {
        attempt: int("attempt")?.and_then(|a| i32::try_from(a).ok()),
        file: filters.id("file")?,
        from: int("from")?,
    };
    let principal = p.clone();
    let (turn, jsonl) = (body.turn, std::sync::Arc::new(body.jsonl.clone()));
    write(
        &state,
        &p,
        key,
        "POST",
        &format!("/work_items/{id}/transcript_parts"),
        &body,
        move |conn| {
            let (principal, jsonl) = (principal.clone(), jsonl.clone());
            Box::pin(async move {
                let t =
                    app::keep_transcript(conn, &principal, id, turn, &jsonl, origin, now()).await?;
                reply(
                    201,
                    &TranscriptPartOut {
                        kind: "transcript_part",
                        seq: t.seq,
                        work_item_id: id_s(t.work_item_id),
                        attempt: t.attempt,
                        turn: t.turn,
                        size: t.size,
                        created_at: wire_time::format(t.created_at),
                    },
                )
            })
        },
    )
    .await
}

#[derive(Debug, Deserialize, IntoParams)]
#[into_params(parameter_in = Query)]
#[allow(dead_code)]
pub struct TranscriptOriginQuery {
    /// The attempt the runner runs for.
    pub attempt: Option<i32>,
    /// The runner's file the part is of.
    pub file: Option<String>,
    /// The byte offset of the part in that file.
    pub from: Option<i64>,
}

#[derive(Debug, Deserialize, IntoParams)]
#[into_params(parameter_in = Query)]
#[allow(dead_code)]
pub struct AttemptFilter {
    /// Only the parts of this attempt (without the lines that name attempts).
    pub attempt: Option<i32>,
}

/// A Work Item's transcript.
///
/// Every JSON line its supplying Station's runner kept of its sessions, in the order they came, attempt by attempt
/// (`application/x-ndjson`, streamed; empty when there are none). Without `attempt`, a line
/// `{"kind":"attempt","attempt":N}` comes before the parts of each attempt. For Users and Service Accounts who may
/// read the Work Item, and the Station Worker of its customer Station; no other Station Worker. A line is `{at, turn, session, kind, ...}`, as the runner writes it.
#[utoipa::path(
    get, path = "/work_items/{id}/transcript", tag = "work", operation_id = "getTranscript",
    security(("bearer" = [])),
    params(("id" = String, Path, description = ID_PARAM), AttemptFilter),
    responses((status = 200, description = "The transcript", body = String, content_type = "application/x-ndjson"), ReadErrors)
)]
pub async fn get_transcript(
    AxumState(state): AxumState<AppState>,
    Authed(p): Authed,
    Path(id): Path<String>,
    filters: Filters,
) -> Result<axum::response::Response, ApiError> {
    read_work(&p)?;
    let id = path_id(&id)?;
    let attempt = filters
        .text("attempt")
        .map(|a| {
            a.parse::<i32>().map_err(|_| {
                ApiError::field(FieldError::invalid_format(
                    "attempt",
                    "attempt must be a whole number",
                ))
            })
        })
        .transpose()?;
    {
        let mut conn = state.pool.acquire().await?;
        app::check_transcript_reader(&mut conn, &p, id).await?;
    }
    let stream = store::transcript_stream(state.pool.clone(), id, attempt);
    Ok(axum::response::IntoResponse::into_response((
        [(
            axum::http::header::CONTENT_TYPE,
            "application/x-ndjson; charset=utf-8",
        )],
        axum::body::Body::from_stream(stream),
    )))
}
