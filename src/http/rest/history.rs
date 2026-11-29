//! History of a Work Order (SPEC §5.5, §6.1, ADR-0010): the paged list and the SSE stream. Both read
//! `history_events` through `store::history::events`, so they serve the same events as the WebSocket.

use super::{
    common::{PageParams, ReadErrors, path_id},
    work::read_work,
};
use crate::{
    domain::{
        error::{FieldCode, FieldError},
        ids::Uuid,
        principal::Principal,
        time as wire_time,
    },
    http::{
        AppState,
        auth::Authed,
        extract::{Json, Page},
        problem::ApiError,
        streams::{self, Closing, Wake},
    },
    page_schema,
    store::{
        history::{self, EventQuery, EventRow},
        page::{self, Paged},
    },
};
use axum::{
    extract::{Path, State},
    http::{HeaderMap, HeaderName, HeaderValue, header},
    response::{
        IntoResponse, Response,
        sse::{Event, Sse},
    },
};
use serde::Serialize;
use serde_json::{Value, json};
use std::{convert::Infallible, time::Duration};
use tokio::{sync::mpsc, time::MissedTickBehavior};
use utoipa::{IntoParams, ToSchema};
use utoipa_axum::{router::OpenApiRouter, routes};

pub fn router() -> OpenApiRouter<AppState> {
    OpenApiRouter::new()
        .routes(routes!(list_work_order_history))
        .routes(routes!(stream_work_order_history))
}

/// A History Event (SPEC §5.1, §2.4): what happened to a Work Item, in `seq` order across the Instance.
#[derive(Debug, Clone, Serialize, ToSchema, schemars::JsonSchema)]
pub struct HistoryEventOut {
    /// Gap-free, strictly increasing identity of the event; the cursor of every stream.
    pub seq: i64,
    pub at: String,
    /// `submitted`, `created`, `started`, `returned`, `accepted`, `rejected`, `paused`, `resumed`,
    /// `budget_changed`, `work_order_changed`, `spend_reported`, `profile_changed`, `question_asked`,
    /// `question_answered`, `question_closed`, `cursor_moved`, `repository_created`, `handoff_started`,
    /// `pushed_back`, `committed`, `amended`, `cancelled`, `wanted_changed`, `actual_changed`, `session_changed`,
    /// `retried` or `not_responding`.
    pub kind: String,
    /// `user`, `service_account` or `system`.
    pub actor_kind: String,
    pub actor_user_id: Option<String>,
    pub actor_service_account_id: Option<String>,
    pub actor_station_id: Option<String>,
    pub actor_name: String,
    pub work_order_id: String,
    pub work_item_id: String,
    pub target_station_id: Option<String>,
    pub target_floor_revision_id: Option<String>,
    pub from_state: Option<String>,
    pub to_state: Option<String>,
    pub attempt: i32,
    /// Per kind (SPEC §2.4); money as digit strings.
    pub detail: Value,
}

impl From<&EventRow> for HistoryEventOut {
    fn from(r: &EventRow) -> Self {
        let s = |u: Uuid| u.to_string();
        HistoryEventOut {
            seq: r.seq,
            at: wire_time::format(r.at),
            kind: r.kind.clone(),
            actor_kind: r.actor_kind.clone(),
            actor_user_id: r.actor_user_id.map(s),
            actor_service_account_id: r.actor_service_account_id.map(s),
            actor_station_id: r.actor_station_id.map(s),
            actor_name: r.actor_name.clone(),
            work_order_id: s(r.work_order_id),
            work_item_id: s(r.work_item_id),
            target_station_id: r.target_station_id.map(s),
            target_floor_revision_id: r.target_floor_revision_id.map(s),
            from_state: r.from_state.clone(),
            to_state: r.to_state.clone(),
            attempt: r.attempt,
            detail: r.detail.clone(),
        }
    }
}

page_schema!(HistoryPage, HistoryEventOut);

const KINDS: [&str; 27] = [
    "submitted",
    "created",
    "started",
    "returned",
    "accepted",
    "rejected",
    "paused",
    "resumed",
    "budget_changed",
    "work_order_changed",
    "spend_reported",
    "profile_changed",
    "question_asked",
    "question_answered",
    "question_closed",
    "cursor_moved",
    "repository_created",
    "handoff_started",
    "pushed_back",
    "committed",
    "amended",
    "cancelled",
    "wanted_changed",
    "actual_changed",
    "session_changed",
    "retried",
    "not_responding",
];

/// A readable Work Order's last visible seq, or 404: the Work Order must exist and the Actor must be able to read
/// at least one of its Work Items (SPEC §3.3).
pub async fn require_readable(
    state: &AppState,
    principal: &Principal,
    work_order_id: Uuid,
) -> Result<i64, ApiError> {
    let mut conn = state.pool.acquire().await?;
    history::readable_last_seq(&mut conn, principal, work_order_id)
        .await?
        .ok_or_else(ApiError::not_found)
}

fn seq_param(name: &str, v: &str) -> Result<i64, ApiError> {
    v.parse::<i64>().ok().filter(|n| *n >= 0).ok_or_else(|| {
        ApiError::field(FieldError::new(
            name,
            FieldCode::InvalidFormat,
            format!("{name} must be a whole number of 0 or more"),
        ))
    })
}

#[derive(IntoParams)]
#[into_params(parameter_in = Query)]
#[allow(dead_code)]
pub struct HistoryFilters {
    /// Only events with a greater `seq`.
    pub after_seq: Option<i64>,
    /// Only events with a smaller `seq`. Alone, it makes the list descending.
    pub before_seq: Option<i64>,
    /// Only these kinds; repeat the parameter for several.
    pub kind: Option<Vec<String>>,
}

/// The History of a Work Order.
///
/// Events of Work Items the credential may read, by `seq` ascending; with only `before_seq`, descending. The
/// cursor `after` binds the filters.
#[utoipa::path(
    get, path = "/work_orders/{id}/history", tag = "work", operation_id = "listWorkOrderHistory",
    security(("bearer" = [])),
    params(("id" = String, Path, description = "Work Order id"), PageParams, HistoryFilters),
    responses((status = 200, description = "A page of History Events, by seq", body = HistoryPage), ReadErrors)
)]
pub async fn list_work_order_history(
    State(state): State<AppState>,
    Authed(p): Authed,
    Path(id): Path<String>,
    page: Page,
    uri: axum::http::Uri,
) -> Result<Json<Paged<HistoryEventOut>>, ApiError> {
    read_work(&p)?;
    let id = path_id(&id)?;
    let pairs: Vec<(String, String)> = serde_urlencoded::from_str(uri.query().unwrap_or(""))
        .map_err(|_| {
            ApiError::field(FieldError::invalid_format(
                "query",
                "The query string is not valid.",
            ))
        })?;
    let (mut after_seq, mut before_seq, mut kinds) = (None, None, Vec::<String>::new());
    for (k, v) in &pairs {
        match k.as_str() {
            "after_seq" => after_seq = Some(seq_param("after_seq", v)?),
            "before_seq" => before_seq = Some(seq_param("before_seq", v)?),
            "kind" => {
                if !KINDS.contains(&v.as_str()) {
                    return Err(ApiError::field(FieldError::invalid_format(
                        "kind",
                        format!("kind must be one of {}", KINDS.join(", ")),
                    )));
                }
                if !kinds.contains(v) {
                    kinds.push(v.clone());
                }
            }
            _ => {}
        }
    }
    kinds.sort();
    let descending = before_seq.is_some() && after_seq.is_none();
    let (a, b) = (
        after_seq.map(|n| n.to_string()).unwrap_or_default(),
        before_seq.map(|n| n.to_string()).unwrap_or_default(),
    );
    let kind_s = kinds.join(",");
    let filter = page::filter_hash(
        if descending { "seq_desc" } else { "seq_asc" },
        &[("after_seq", &a), ("before_seq", &b), ("kind", &kind_s)],
    );
    let cursor = page::after(&page, &filter)?;
    let mut q = EventQuery {
        after: after_seq.unwrap_or(0),
        before: before_seq,
        kinds,
        descending,
        limit: page::fetch_size(page.limit),
    };
    if let Some(keys) = cursor {
        let seq = keys
            .first()
            .and_then(Value::as_i64)
            .ok_or_else(ApiError::invalid_cursor)?;
        if descending {
            q.before = Some(seq);
        } else {
            q.after = seq;
        }
    }
    require_readable(&state, &p, id).await?;
    let mut conn = state.pool.acquire().await?;
    let rows = history::events(&mut conn, &p, id, &q).await?;
    let paged = page::finish(rows, page.limit, &filter, |r| vec![json!(r.seq)]);
    Ok(Json(Paged {
        data: paged.data.iter().map(HistoryEventOut::from).collect(),
        next_cursor: paged.next_cursor,
    }))
}

#[derive(IntoParams)]
#[into_params(parameter_in = Query)]
#[allow(dead_code)]
pub struct StreamParams {
    /// Resume after this `seq` (the `Last-Event-ID` header wins). Default 0: every event.
    pub after_seq: Option<i64>,
}

/// Stream the History of a Work Order (Server-Sent Events).
///
/// `200 text/event-stream`. Each event is `event: history_event`, `id: <seq>` and one line of JSON `data` (a
/// HistoryEvent), in `seq` order, exactly once after the cursor (`Last-Event-ID` or `after_seq`; the header wins;
/// a cursor above the latest `seq` waits). `: heartbeat` comments keep the connection alive (at most every 30 s);
/// `retry: 3000` is sent once at the start. Only events of Work Items the credential may read are sent. When the
/// token is revoked or expires the stream sends `event: closing` with `data: {"reason":"token_revoked"}` and ends;
/// on server shutdown the reason is `server_shutdown`. A malformed cursor is `422` before the stream starts.
#[utoipa::path(
    get, path = "/work_orders/{id}/history/stream", tag = "work", operation_id = "streamWorkOrderHistory",
    security(("bearer" = [])),
    params(("id" = String, Path, description = "Work Order id"), StreamParams,
           ("Last-Event-ID" = Option<String>, Header, description = "The `seq` of the last event processed; wins over `after_seq`.")),
    responses(
        (status = 200, description = "Server-Sent Events: `history_event` frames (data: HistoryEvent), heartbeat comments, a final `closing`.",
         content_type = "text/event-stream", body = HistoryEventOut),
        ReadErrors
    )
)]
pub async fn stream_work_order_history(
    State(state): State<AppState>,
    Authed(p): Authed,
    Path(id): Path<String>,
    headers: HeaderMap,
    uri: axum::http::Uri,
) -> Result<Response, ApiError> {
    read_work(&p)?;
    let id = path_id(&id)?;
    let from_header = headers
        .get("last-event-id")
        .map(|v| {
            v.to_str()
                .map_err(|_| {
                    ApiError::field(FieldError::invalid_format("Last-Event-ID", "must be a seq"))
                })
                .and_then(|s| seq_param("Last-Event-ID", s))
        })
        .transpose()?;
    let from_query = serde_urlencoded::from_str::<Vec<(String, String)>>(uri.query().unwrap_or(""))
        .map_err(|_| {
            ApiError::field(FieldError::invalid_format(
                "query",
                "The query string is not valid.",
            ))
        })?
        .into_iter()
        .rev()
        .find(|(k, _)| k == "after_seq")
        .map(|(_, v)| seq_param("after_seq", &v))
        .transpose()?;
    let cursor = from_header.or(from_query).unwrap_or(0);
    require_readable(&state, &p, id).await?;

    let (tx, rx) = mpsc::channel::<Event>(64);
    tokio::spawn(run_stream(state, p, id, cursor, tx));
    let body = futures_util::stream::unfold(rx, |mut rx| async move {
        rx.recv().await.map(|e| (Ok::<_, Infallible>(e), rx))
    });
    let mut resp = Sse::new(body).into_response();
    let h = resp.headers_mut();
    h.insert(header::CACHE_CONTROL, HeaderValue::from_static("no-store"));
    h.insert(
        HeaderName::from_static("x-accel-buffering"),
        HeaderValue::from_static("no"),
    );
    Ok(resp)
}

fn closing_event(c: Closing) -> Event {
    Event::default()
        .event("closing")
        .data(json!({"reason": c.reason()}).to_string())
}

/// The delivery loop of ADR-0010 for one SSE connection.
async fn run_stream(
    state: AppState,
    principal: Principal,
    work_order_id: Uuid,
    mut cursor: i64,
    tx: mpsc::Sender<Event>,
) {
    let cfg = &state.config;
    let mut wakes = state.hub.history();
    let mut revocations = state.hub.revocations();
    let mut shutdown = state.hub.shutdown_signal();
    let mut poll = tokio::time::interval(cfg.stream_poll_interval);
    let mut beat = tokio::time::interval(cfg.sse_heartbeat_interval.min(Duration::from_secs(30)));
    let mut recheck = tokio::time::interval(cfg.ws_auth_recheck_interval);
    for i in [&mut poll, &mut beat, &mut recheck] {
        i.set_missed_tick_behavior(MissedTickBehavior::Delay);
        i.tick().await; // the first tick is immediate
    }
    if tx
        .send(Event::default().retry(Duration::from_millis(3000)))
        .await
        .is_err()
    {
        return;
    }
    let mut drain = true;
    loop {
        if drain {
            loop {
                let rows = match streams::next_events(
                    &state.pool,
                    &principal,
                    work_order_id,
                    cursor,
                )
                .await
                {
                    Ok(r) => r,
                    Err(e) => {
                        tracing::warn!(error = %e.detail, "stream query failed; closing");
                        return;
                    }
                };
                for r in &rows {
                    let ev = Event::default()
                        .event("history_event")
                        .id(r.seq.to_string())
                        .data(serde_json::to_string(&HistoryEventOut::from(r)).unwrap_or_default());
                    if tx.send(ev).await.is_err() {
                        return;
                    }
                    cursor = r.seq;
                }
                if (rows.len() as i64) < streams::PAGE {
                    break;
                }
            }
            drain = false;
        }
        let mut check = false;
        tokio::select! {
            () = tx.closed() => return,
            w = wakes.recv() => match w {
                Ok(Wake::Order(id)) => drain = id == work_order_id,
                Ok(Wake::All) | Err(_) => drain = true,
            },
            _ = poll.tick() => drain = true,
            _ = beat.tick() => {
                if tx.send(Event::default().comment("heartbeat")).await.is_err() { return; }
            }
            _ = revocations.recv() => check = true,
            _ = recheck.tick() => check = true,
            _ = shutdown.changed() => {
                let _ = tx.send(closing_event(Closing::ServerShutdown)).await;
                return;
            }
        }
        if check {
            match streams::credential_alive(&state.pool, &principal).await {
                Ok(false) => {
                    let _ = tx
                        .send(closing_event(Closing::for_credential(
                            &principal.credential,
                        )))
                        .await;
                    return;
                }
                Ok(true) => {}
                Err(e) => tracing::warn!(error = %e.detail, "credential re-check failed"),
            }
        }
    }
}
