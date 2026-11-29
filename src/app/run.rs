//! The run record of a Work Item (ADR-0022): `wanted`, kept up to date by Matara each time an action writes History,
//! and `actual`, reported by the infrastructure that runs the item's Floor with its own identity (ADR-0024), or for
//! one release by the supplying Station's Worker. Matara records both and enforces neither.

use super::{
    grants,
    tx::Locks,
    work::{ev, event_actor, visible},
};
use crate::{
    domain::{
        error::{FieldCode, FieldError},
        grant::Purpose,
        ids::Uuid,
        policy::{self, Action},
        principal::Principal,
        run::{
            self, Actual, Held, HoldFacts, HoldKind, REASON_MAX, SessionStatus, WAITING_FOR_MAX,
            Wanted,
        },
        text, time as wire_time,
        work::State,
    },
    http::problem::ApiError,
    store::{
        history::{self, EventActor, NewEvent},
        work::{self as store, ItemRow},
    },
};
use serde_json::{Value, json};
use sqlx::PgConnection;
use time::{OffsetDateTime, format_description::well_known::Rfc3339};

fn opt_id(v: Option<Uuid>) -> Value {
    v.map_or(Value::Null, |u| json!(u.to_string()))
}

/// Append `events` to History (`store::history::append`), first working out `wanted` again for every Work Item they
/// are about: when it changed, store it and add a `wanted_changed` event after the item's own. Every action on Work
/// Items writes its History through this, so an action that changes a State or a Question cannot leave `wanted`
/// behind. The caller holds the Work Order lock.
pub async fn append(
    conn: &mut PgConnection,
    locks: &mut Locks,
    events: &[NewEvent],
) -> Result<Vec<i64>, ApiError> {
    let mut all = events.to_vec();
    let mut seen: Vec<Uuid> = Vec::new();
    for e in events {
        if seen.contains(&e.work_item_id) {
            continue;
        }
        seen.push(e.work_item_id);
        // an explicit act on the item clears its hold (ADR-0023): nothing else does
        let act = events
            .iter()
            .any(|x| x.work_item_id == e.work_item_id && EXPLICIT_ACTS.contains(&x.kind));
        if let Some(changed) = refresh_wanted(conn, e.work_item_id, e.at, act).await? {
            all.push(changed);
        }
    }
    history::append(conn, locks, &all).await
}

/// The History kinds that clear a hold: the customer's `retry`, and a change of the item by its customer (`amended`,
/// `rejected`, `cancelled`). A pause or a resume by the Budget, an answered Question, a message and time do not.
const EXPLICIT_ACTS: [&str; 4] = ["retried", "amended", "rejected", "cancelled"];

/// `wanted` of the item worked out again; the `wanted_changed` event when it (or the Question it waits on, or why)
/// changed. Also keeps the hold of the item (`run::hold`): sets it when the rule finds one, clears it when `act`
/// says an explicit act is in the events being written.
async fn refresh_wanted(
    conn: &mut PgConnection,
    id: Uuid,
    at: OffsetDateTime,
    act: bool,
) -> Result<Option<NewEvent>, ApiError> {
    let i = store::wanted_inputs(conn, id)
        .await?
        .ok_or_else(ApiError::internal)?;
    let state = State::parse(&i.state).ok_or_else(ApiError::internal)?;
    let stored = match (
        i.held_kind.as_deref().and_then(HoldKind::parse),
        &i.held_detail,
    ) {
        (Some(kind), Some(detail)) if !act => Some(Held {
            kind,
            detail: detail.clone(),
        }),
        _ => None,
    };
    let (cleared_at, base) = if act {
        (Some(at), i.actual_crashes)
    } else {
        // the operator resetting the count below the base starts the count afresh
        (i.held_cleared_at, i.held_crash_base.min(i.actual_crashes))
    };
    // the silences in a row are Matara's own count (ADR-0026): an explicit act starts it afresh
    let silences = if act { 0 } else { i.silences };
    let held = if state.is_terminal() {
        stored.clone()
    } else {
        run::hold(&HoldFacts {
            stored: stored.clone(),
            cleared_at,
            crash_base: base,
            crashes: i.actual_crashes,
            actual_reason: i.actual_reason.as_deref(),
            session_status: i.session_status.as_deref(),
            session_since: i.session_since,
            session_reason: i.session_reason.as_deref(),
            silences,
            silent_after: i.not_responding_after,
        })
    };
    if held.as_ref().map(|h| (h.kind, &h.detail))
        != i.held_kind
            .as_deref()
            .and_then(HoldKind::parse)
            .zip(i.held_detail.as_ref())
        || cleared_at != i.held_cleared_at
        || base != i.held_crash_base
        || silences != i.silences
    {
        store::set_hold(
            conn,
            id,
            &store::HoldWrite {
                kind: held.as_ref().map(|h| h.kind),
                detail: held.as_ref().map(|h| h.detail.as_str()),
                cleared_at,
                crash_base: base,
                silences,
            },
        )
        .await?;
    }
    let (new, reason) = run::wanted(
        state,
        i.waited_question_id.is_some(),
        held.as_ref().map(|h| h.kind),
    );
    let question = match new {
        Wanted::Stopped => None,
        _ => i.waited_question_id,
    };
    let reason_s = reason.map(run::WantedReason::as_str);
    if new.as_str() == i.wanted && question == i.wanted_question_id {
        if reason_s == i.wanted_reason.as_deref() {
            return Ok(None);
        }
        // a change of why alone (customer, budget, question) is stored without an event and `since` stays; a
        // hold starting or ending is news
        let was_held = i
            .wanted_reason
            .as_deref()
            .is_some_and(|r| r.starts_with("held_"));
        let news = was_held || reason.is_some_and(run::WantedReason::is_held);
        let since = if news { at } else { i.wanted_since };
        store::set_wanted(conn, id, new, question, reason, since).await?;
        if !news {
            return Ok(None);
        }
    } else {
        store::set_wanted(conn, id, new, question, reason, at).await?;
    }
    let text = held
        .as_ref()
        .filter(|_| reason.is_some_and(run::WantedReason::is_held))
        .map(|h| h.detail.as_str());
    Ok(Some(NewEvent {
        at,
        kind: "wanted_changed",
        actor: EventActor::System,
        work_order_id: i.work_order_id,
        work_item_id: id,
        target_station_id: Some(i.supplying_station_id),
        target_floor_revision_id: None,
        from_state: None,
        to_state: None,
        attempt: i.attempt,
        detail: json!({
            "old": i.wanted, "new": new.as_str(), "question_id": opt_id(question),
            "old_reason": i.wanted_reason, "reason": reason_s, "reason_text": text,
        }),
    }))
}

#[derive(Debug, Clone)]
pub struct ActualIn {
    pub value: String,
    pub waiting_for: Option<String>,
    pub reason: Option<String>,
    pub crashes: Option<i64>,
    pub run: Option<i64>,
}

/// A whole number the wire carries as 64 bits, checked to be at least `min` and to fit what is stored.
fn count(pointer: &str, field: &str, v: Option<i64>, min: i64) -> Result<Option<i32>, FieldError> {
    match v {
        None => Ok(None),
        Some(n) => i32::try_from(n)
            .ok()
            .filter(|n| i64::from(*n) >= min)
            .map(Some)
            .ok_or_else(|| {
                FieldError::out_of_range(
                    pointer,
                    format!("{field} must be a whole number of at least {min}"),
                )
            }),
    }
}

/// Record what actually happens to the item, as the infrastructure that runs its Floor reports it (a Service
/// Account granted the Floor to run it, ADR-0024), or the supplying Station's Worker for one release. Allowed in
/// every State: Matara records what it is told. The same report again changes nothing and writes no event; the rules
/// on `run` hold whoever reports.
pub async fn report_actual(
    conn: &mut PgConnection,
    p: &Principal,
    id: Uuid,
    i: &ActualIn,
    at: OffsetDateTime,
) -> Result<ItemRow, ApiError> {
    let item = visible(conn, p, id).await?;
    let runs_floor = match store::work_order_floor(conn, item.work_order_id).await? {
        Some(floor) => grants::holds(conn, p, floor, Purpose::Runs).await?,
        None => false,
    };
    if !policy::authorize(
        p,
        &Action::ReportActual {
            supplier: item.supplying_station_id,
            runs_floor,
        },
    )
    .is_allowed()
    {
        return Err(ApiError::forbidden(
            "The credential does not allow reporting what happens to this Work Item.",
        ));
    }
    let mut errors = Vec::new();
    let value = Actual::parse(&i.value);
    if value.is_none() {
        errors.push(FieldError::invalid_format(
            "/value",
            "value must be running, waiting, suspended, stopped or crashed",
        ));
    }
    let waiting_for = i.waiting_for.as_deref().filter(|s| !s.is_empty());
    match (value, waiting_for) {
        (Some(Actual::Waiting), None) => {
            errors.push(FieldError::required("/waiting_for", "waiting_for"))
        }
        (Some(Actual::Waiting), Some(w)) => {
            if let Err(e) = text::required("/waiting_for", "waiting_for", w, WAITING_FOR_MAX) {
                errors.push(e);
            }
        }
        (Some(_), Some(_)) => errors.push(FieldError::new(
            "/waiting_for",
            FieldCode::NotAllowed,
            "waiting_for is only for the value waiting",
        )),
        _ => {}
    }
    let reason = i.reason.as_deref().filter(|s| !s.is_empty());
    if let Some(r) = reason
        && let Err(e) = text::optional("/reason", "reason", r, REASON_MAX)
    {
        errors.push(e);
    }
    let crashes = count("/crashes", "crashes", i.crashes, 0)
        .map_err(|e| errors.push(e))
        .unwrap_or(None);
    let run = count("/run", "run", i.run, 0)
        .map_err(|e| errors.push(e))
        .unwrap_or(None);
    let Some(value) = value.filter(|_| errors.is_empty()) else {
        return Err(ApiError::invalid_field(errors));
    };
    let actor = event_actor(conn, p).await?;
    let mut locks = Locks::new();
    locks.work_orders(conn, &[item.work_order_id]).await?;
    let item = store::get_item(conn, id)
        .await?
        .ok_or_else(ApiError::internal)?;
    if let Some(r) = run
        && r < item.actual_run
    {
        return Err(ApiError::conflict(format!(
            "The report is for run {r}, but this Work Item is already at run {}: a run is never lowered.",
            item.actual_run
        )));
    }
    if item.actual.as_deref() == Some(value.as_str())
        && item.actual_waiting_for.as_deref() == waiting_for
        && item.actual_reason.as_deref() == reason
        && crashes.is_none_or(|c| c == item.actual_crashes)
        && run.is_none_or(|r| r == item.actual_run)
    {
        return Ok(item);
    }
    let write = store::ActualWrite {
        value,
        waiting_for,
        reason,
        crashes,
        run,
    };
    store::set_actual(conn, id, &write, at).await?;
    let mut e = ev(at, "actual_changed", &actor, &item);
    let mut detail = json!({
        "old": item.actual, "new": value.as_str(), "waiting_for": waiting_for, "reason": reason,
    });
    // `crashes` and `run` are in the event only when the report carried them.
    if let Some(c) = crashes {
        detail["crashes"] = json!(c);
    }
    if let Some(r) = run {
        detail["run"] = json!(r);
    }
    e.detail = detail;
    append(conn, &mut locks, &[e]).await?;
    store::get_item(conn, id)
        .await?
        .ok_or_else(ApiError::internal)
}

#[derive(Debug, Clone)]
pub struct SessionIn {
    pub status: String,
    pub waiting_for: Option<String>,
    /// RFC 3339.
    pub until: Option<String>,
    pub reason: Option<String>,
    pub retry: Option<i64>,
    pub retries: Option<i64>,
    pub turn: Option<i64>,
    pub run: Option<i64>,
}

fn not_allowed(pointer: &str, field: &str, status: SessionStatus) -> FieldError {
    FieldError::new(
        pointer,
        FieldCode::NotAllowed,
        format!("{field} is not allowed with the status {}", status.as_str()),
    )
}

/// Record what the runner says it does for the item (ADR-0023). Allowed in every State, as `actual` is. A report
/// whose `run` is older than the item's `actual.run` (the operator started or woke the actor since) is refused with
/// `409`. The same report again changes nothing, writes no event and keeps `since`.
pub async fn report_session(
    conn: &mut PgConnection,
    p: &Principal,
    id: Uuid,
    i: &SessionIn,
    at: OffsetDateTime,
) -> Result<ItemRow, ApiError> {
    let item = visible(conn, p, id).await?;
    if !policy::authorize(
        p,
        &Action::ReportSession {
            supplier: item.supplying_station_id,
        },
    )
    .is_allowed()
    {
        return Err(ApiError::forbidden(
            "The credential does not allow reporting the session of this Work Item.",
        ));
    }
    let mut errors = Vec::new();
    let status = SessionStatus::parse(&i.status);
    if status.is_none() {
        errors.push(FieldError::invalid_format(
            "/status",
            "status must be working, idle, waiting, retrying or gave_up",
        ));
    }
    let waiting_for = i.waiting_for.as_deref().filter(|s| !s.is_empty());
    let reason = i.reason.as_deref().filter(|s| !s.is_empty());
    let mut until = None;
    if let Some(s) = i.until.as_deref() {
        match OffsetDateTime::parse(s, &Rfc3339) {
            // the column keeps microseconds: compare what will be stored
            Ok(t) => {
                until = Some(
                    t.replace_nanosecond(t.nanosecond() / 1000 * 1000)
                        .unwrap_or(t),
                )
            }
            Err(_) => errors.push(FieldError::invalid_format(
                "/until",
                "until must be an RFC 3339 timestamp",
            )),
        }
    }
    if let Some(st) = status {
        match (st, waiting_for) {
            (SessionStatus::Waiting, None) => {
                errors.push(FieldError::required("/waiting_for", "waiting_for"))
            }
            (SessionStatus::Waiting, Some(w)) => {
                if let Err(e) = text::required("/waiting_for", "waiting_for", w, WAITING_FOR_MAX) {
                    errors.push(e);
                }
            }
            (_, Some(_)) => errors.push(not_allowed("/waiting_for", "waiting_for", st)),
            _ => {}
        }
        let has_until = i.until.is_some();
        match st {
            SessionStatus::Retrying if !has_until => {
                errors.push(FieldError::required("/until", "until"))
            }
            SessionStatus::Waiting | SessionStatus::Retrying => {}
            _ if has_until => errors.push(not_allowed("/until", "until", st)),
            _ => {}
        }
        match (st, reason) {
            (SessionStatus::GaveUp, None) => errors.push(FieldError::required("/reason", "reason")),
            (SessionStatus::Working, Some(_)) => errors.push(not_allowed("/reason", "reason", st)),
            (_, Some(r)) => {
                if let Err(e) = text::optional("/reason", "reason", r, REASON_MAX) {
                    errors.push(e);
                }
            }
            _ => {}
        }
    }
    let retry = count("/retry", "retry", i.retry, 1)
        .map_err(|e| errors.push(e))
        .unwrap_or(None);
    let retries = count("/retries", "retries", i.retries, 1)
        .map_err(|e| errors.push(e))
        .unwrap_or(None);
    let turn = count("/turn", "turn", i.turn, 1)
        .map_err(|e| errors.push(e))
        .unwrap_or(None);
    let run = count("/run", "run", i.run, 0)
        .map_err(|e| errors.push(e))
        .unwrap_or(None);
    if let Some(st) = status {
        let retrying = st == SessionStatus::Retrying;
        let retry_fields = [
            ("/retry", "retry", i.retry.is_some()),
            ("/retries", "retries", i.retries.is_some()),
        ];
        for (pointer, field, present) in retry_fields {
            match (retrying, present) {
                (true, false) => errors.push(FieldError::required(pointer, field)),
                (false, true) => errors.push(not_allowed(pointer, field, st)),
                _ => {}
            }
        }
        if let (Some(a), Some(b)) = (retry, retries)
            && b < a
        {
            errors.push(FieldError::out_of_range(
                "/retries",
                "retries must be at least retry",
            ));
        }
    }
    let Some(status) = status.filter(|_| errors.is_empty()) else {
        return Err(ApiError::invalid_field(errors));
    };
    let actor = event_actor(conn, p).await?;
    let mut locks = Locks::new();
    locks.work_orders(conn, &[item.work_order_id]).await?;
    let item = store::get_item(conn, id)
        .await?
        .ok_or_else(ApiError::internal)?;
    if let Some(r) = run
        && r < item.actual_run
    {
        return Err(ApiError::conflict(format!(
            "The report is for run {r}, but the operator has started run {} of this Work Item since.",
            item.actual_run
        )));
    }
    if run.is_none() && item.session_run.is_some() {
        return Err(ApiError::conflict(
            "The session was reported with a run; a report without one cannot replace it.",
        ));
    }
    if item.session_status.as_deref() == Some(status.as_str())
        && item.session_waiting_for.as_deref() == waiting_for
        && item.session_until == until
        && item.session_reason.as_deref() == reason
        && item.session_retry == retry
        && item.session_retries == retries
        && item.session_turn == turn
        && item.session_run == run
    {
        return Ok(item);
    }
    let write = store::SessionWrite {
        status,
        waiting_for,
        until,
        reason,
        retry,
        retries,
        turn,
        run,
    };
    store::set_session(conn, id, &write, at).await?;
    let mut e = ev(at, "session_changed", &actor, &item);
    e.detail = json!({
        "old": item.session_status, "new": status.as_str(), "waiting_for": waiting_for,
        "until": until.map(wire_time::format), "reason": reason, "retry": retry, "retries": retries,
        "turn": turn, "run": run,
    });
    append(conn, &mut locks, &[e]).await?;
    store::get_item(conn, id)
        .await?
        .ok_or_else(ApiError::internal)
}

/// Ask for the item to be started again after it was held (ADR-0023): by its customer (a Work Order's customer, or
/// the Worker of the ordering Station of a child) or an Owner. The hold clears, `wanted` is worked out again and
/// the runner's operator starts the item afresh. `409` when the item is not held, or its State is not one where an
/// agent runs (`in_handoff` or `in_work`).
pub async fn retry(
    conn: &mut PgConnection,
    p: &Principal,
    id: Uuid,
    reason: Option<&str>,
    at: OffsetDateTime,
) -> Result<ItemRow, ApiError> {
    let item = visible(conn, p, id).await?;
    if !policy::authorize(
        p,
        &Action::Retry {
            customer_station: item.customer_station_id,
        },
    )
    .is_allowed()
    {
        return Err(ApiError::forbidden(
            "The credential does not allow asking for a retry of this Work Item.",
        ));
    }
    let reason = reason.filter(|r| !r.is_empty());
    if let Some(r) = reason {
        text::optional("/reason", "reason", r, text::LONG_TEXT_MAX).map_err(ApiError::field)?;
    }
    let actor = event_actor(conn, p).await?;
    let mut locks = Locks::new();
    locks.work_orders(conn, &[item.work_order_id]).await?;
    let item = store::get_item(conn, id)
        .await?
        .ok_or_else(ApiError::internal)?;
    if !matches!(item.state.as_str(), "in_handoff" | "in_work") {
        return Err(ApiError::invalid_state(
            "The Work Item can be retried only while in_handoff or in_work. It is not now: amend it, or, if it is paused, raise its budget and then retry.",
        ));
    }
    let Some(kind) = item.held_kind.clone() else {
        return Err(ApiError::conflict(
            "The Work Item is not held: nothing gave up on it, and it did not crash in a row.",
        ));
    };
    let mut e = ev(at, "retried", &actor, &item);
    e.target_station_id = Some(item.supplying_station_id);
    e.detail = json!({"held": kind, "held_detail": item.held_detail, "reason": reason});
    append(conn, &mut locks, &[e]).await?;
    store::get_item(conn, id)
        .await?
        .ok_or_else(ApiError::internal)
}
