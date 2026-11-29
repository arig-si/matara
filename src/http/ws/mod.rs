//! `/websocket/v1` (SPEC §6.2, ADR-0010, ADR-0011): subscriptions to History and Work commands over one socket.
//!
//! Authentication happens before the upgrade. Each connection is one task that owns every subscription's cursor;
//! events come from the same query as the REST list and the SSE stream, so the guarantee is the same: every
//! readable event after the cursor, once, in `seq` order, also after a reconnect.

pub mod messages;

use super::{
    AppState,
    extract::IdempotencyKey,
    problem::ApiError,
    rest::{
        common::path_id,
        history::HistoryEventOut,
        work::{
            Channel, RejectBody, accept_cmd, change_budget_cmd, change_work_order_cmd, read_work,
            reject_cmd,
        },
    },
    streams::{self, Closing, Wake},
};
use crate::{
    app::auth,
    domain::{
        error::{Code, FieldCode, FieldError},
        ids::{Uuid, parse_id},
        principal::Principal,
    },
    store::history,
};
use axum::{
    extract::{
        State, WebSocketUpgrade,
        ws::{CloseFrame, Message, WebSocket, rejection::WebSocketUpgradeRejection},
    },
    http::{HeaderMap, header},
    response::{IntoResponse, Response},
};
use futures_util::{SinkExt, StreamExt};
use messages::{Action, ClientMessage, ClosingReason, Command, ServerMessage};
use serde_json::{Value, json};
use std::{
    collections::{HashMap, HashSet},
    time::Duration,
};
use time::OffsetDateTime;
use tokio::{
    sync::{mpsc, watch},
    time::{Instant, MissedTickBehavior},
};

const SUBPROTOCOL: &str = "matara.v1";
const TOKEN_PROTOCOL_PREFIX: &str = "matara.bearer.";
const PING_EVERY: Duration = Duration::from_secs(30);
const PONG_WITHIN: Duration = Duration::from_secs(60);
const CLOSE_CREDENTIAL: u16 = 4401;
const CLOSE_GOING_AWAY: u16 = 1001;
const CLOSE_UNSUPPORTED: u16 = 1003;
const CLOSE_POLICY: u16 = 1008;

/// How the connection proved who it is; kept to re-check it (ADR-0011).
#[derive(Debug, Clone)]
enum Cred {
    Token(String),
    Session,
}

/// The origin (`scheme://host[:port]`) of `MATARA_BASE_URL`.
fn base_origin(base_url: &str) -> String {
    let (scheme, rest) = base_url.split_once("://").unwrap_or(("http", base_url));
    let host = rest.split('/').next().unwrap_or(rest);
    format!("{scheme}://{host}")
}

fn token_from_subprotocol(headers: &HeaderMap) -> Option<String> {
    headers
        .get_all(header::SEC_WEBSOCKET_PROTOCOL)
        .iter()
        .filter_map(|v| v.to_str().ok())
        .flat_map(|v| v.split(','))
        .map(str::trim)
        .find_map(|p| p.strip_prefix(TOKEN_PROTOCOL_PREFIX))
        .map(str::to_owned)
}

fn bearer(headers: &HeaderMap) -> Option<&str> {
    let value = headers.get(header::AUTHORIZATION)?.to_str().ok()?;
    let (scheme, token) = value.split_once(' ')?;
    (scheme.eq_ignore_ascii_case("bearer") && !token.is_empty() && !token.contains(' '))
        .then_some(token)
}

/// ADR-0011 precedence: the Authorization header, then the subprotocol token, then the Session cookie (only with a
/// strict Origin). A token that is present but invalid is `401` and never falls back to the cookie.
async fn authenticate(
    state: &AppState,
    headers: &HeaderMap,
) -> Result<(Principal, Cred), ApiError> {
    let now = OffsetDateTime::now_utc();
    let token = bearer(headers)
        .map(str::to_owned)
        .or_else(|| token_from_subprotocol(headers));
    if let Some(token) = token {
        let p = auth::authenticate_token(&state.pool, &state.keys, &token, now).await?;
        return Ok((p, Cred::Token(token)));
    }
    if headers.get(header::COOKIE).is_none() {
        return Err(ApiError::unauthorized());
    }
    let origin = headers.get(header::ORIGIN).and_then(|v| v.to_str().ok());
    if origin != Some(base_origin(&state.config.base_url).as_str()) {
        return Err(ApiError::forbidden(
            "A Session cookie is accepted only from this server's own origin.",
        ));
    }
    let p = session_principal(state, headers, now).await?;
    Ok((p, Cred::Session))
}

pub async fn upgrade(
    State(state): State<AppState>,
    headers: HeaderMap,
    ws: Result<WebSocketUpgrade, WebSocketUpgradeRejection>,
) -> Result<Response, ApiError> {
    let ws = ws.map_err(|_| {
        ApiError::new(
            Code::WebsocketUpgradeRequired,
            "This is a WebSocket endpoint: send an upgrade request.",
        )
    })?;
    let (principal, cred) = authenticate(&state, &headers).await?;
    read_work(&principal)?;
    let max = state.config.ws_max_message_bytes;
    Ok(ws
        .protocols([SUBPROTOCOL])
        .max_message_size(max)
        .max_frame_size(max)
        .on_upgrade(move |socket| Connection::run(state, principal, cred, socket))
        .into_response())
}

/// Why a connection ends.
enum End {
    /// The credential ended.
    Credential(Closing),
    Shutdown,
    /// The client does not read fast enough.
    Overflow,
    Binary,
    /// The peer is gone or sent a close.
    Gone,
    /// No pong in time.
    Silent,
}

struct Subscription {
    cursor: i64,
}

struct Connection {
    state: AppState,
    principal: Principal,
    cred: Cred,
    out: mpsc::Sender<Message>,
    subs: HashMap<Uuid, Subscription>,
    dirty: HashSet<Uuid>,
}

impl Connection {
    async fn run(state: AppState, principal: Principal, cred: Cred, socket: WebSocket) {
        let (mut sink, mut stream) = socket.split();
        let (out, mut queue) = mpsc::channel::<Message>(state.config.ws_outbound_queue);
        let (kill_tx, mut kill_rx) = watch::channel::<Option<(u16, &'static str)>>(None);
        let writer = tokio::spawn(async move {
            loop {
                tokio::select! {
                    biased;
                    _ = kill_rx.changed() => {
                        let (code, reason) = (*kill_rx.borrow()).unwrap_or((CLOSE_GOING_AWAY, ""));
                        let frame = Message::Close(Some(CloseFrame { code, reason: reason.into() }));
                        let _ = tokio::time::timeout(Duration::from_secs(2), sink.send(frame)).await;
                        break;
                    }
                    m = queue.recv() => match m {
                        Some(m) => {
                            let closing = matches!(m, Message::Close(_));
                            if sink.send(m).await.is_err() || closing { break; }
                        }
                        None => break,
                    },
                }
            }
        });

        let mut conn = Connection {
            state,
            principal,
            cred,
            out,
            subs: HashMap::new(),
            dirty: HashSet::new(),
        };
        let end = conn.serve(&mut stream).await;
        let kill = |code, reason| {
            let _ = kill_tx.send(Some((code, reason)));
        };
        match end {
            End::Credential(c) => {
                conn.close_gracefully(Some(c), CLOSE_CREDENTIAL, "credential ended")
            }
            End::Shutdown => conn.close_gracefully(
                Some(Closing::ServerShutdown),
                CLOSE_GOING_AWAY,
                "server shutting down",
            ),
            End::Overflow => kill(CLOSE_POLICY, "client too slow"),
            End::Binary => kill(CLOSE_UNSUPPORTED, "binary frames are not supported"),
            End::Silent => kill(CLOSE_POLICY, "no pong"),
            End::Gone => {}
        }
        drop(conn);
        let _ = tokio::time::timeout(Duration::from_secs(3), writer).await;
    }

    /// `closing` then the close frame, after everything already queued.
    fn close_gracefully(&self, why: Option<Closing>, code: u16, reason: &'static str) {
        if let Some(c) = why {
            let _ = self.out.try_send(Message::Text(
                ServerMessage::Closing {
                    reason: match c {
                        Closing::TokenRevoked => ClosingReason::TokenRevoked,
                        Closing::SessionEnded => ClosingReason::SessionEnded,
                        Closing::ServerShutdown => ClosingReason::ServerShutdown,
                    },
                }
                .text()
                .into(),
            ));
        }
        let _ = self.out.try_send(Message::Close(Some(CloseFrame {
            code,
            reason: reason.into(),
        })));
    }

    fn push(&self, m: &ServerMessage) -> Result<(), End> {
        match self.out.try_send(Message::Text(m.text().into())) {
            Ok(()) => Ok(()),
            Err(mpsc::error::TrySendError::Full(_)) => Err(End::Overflow),
            Err(mpsc::error::TrySendError::Closed(_)) => Err(End::Gone),
        }
    }

    fn push_error(&self, id: Option<String>, e: &ApiError) -> Result<(), End> {
        self.push(&ServerMessage::Error {
            id,
            error: e.body(),
        })
    }

    async fn serve(&mut self, stream: &mut futures_util::stream::SplitStream<WebSocket>) -> End {
        let cfg = self.state.config.clone();
        let mut wakes = self.state.hub.history();
        let mut revocations = self.state.hub.revocations();
        let mut shutdown = self.state.hub.shutdown_signal();
        let mut poll = tokio::time::interval(cfg.stream_poll_interval);
        let mut recheck = tokio::time::interval(cfg.ws_auth_recheck_interval);
        let mut ping = tokio::time::interval(PING_EVERY);
        for i in [&mut poll, &mut recheck, &mut ping] {
            i.set_missed_tick_behavior(MissedTickBehavior::Delay);
            i.tick().await;
        }
        let mut last_pong = Instant::now();
        loop {
            if let Err(end) = self.drain().await {
                return end;
            }
            let mut check = false;
            tokio::select! {
                msg = stream.next() => match msg {
                    None | Some(Err(_) | Ok(Message::Close(_))) => return End::Gone,
                    Some(Ok(Message::Text(t))) => {
                        if let Err(end) = self.on_text(t.as_str()).await { return end; }
                    }
                    Some(Ok(Message::Binary(_))) => return End::Binary,
                    Some(Ok(Message::Pong(_))) => last_pong = Instant::now(),
                    Some(Ok(Message::Ping(_))) => {}
                },
                w = wakes.recv() => match w {
                    Ok(Wake::Order(id)) => { if self.subs.contains_key(&id) { self.dirty.insert(id); } }
                    Ok(Wake::All) | Err(_) => self.dirty.extend(self.subs.keys().copied()),
                },
                _ = poll.tick() => self.dirty.extend(self.subs.keys().copied()),
                _ = revocations.recv() => check = true,
                _ = recheck.tick() => check = true,
                _ = ping.tick() => {
                    if last_pong.elapsed() > PONG_WITHIN { return End::Silent; }
                    if self.out.try_send(Message::Ping(Vec::new().into())).is_err() { return End::Overflow; }
                }
                _ = shutdown.changed() => return End::Shutdown,
            }
            if check && let Err(end) = self.refresh().await {
                return end;
            }
        }
    }

    /// Re-authenticate: the credential must still stand; the Principal is reloaded so a role change applies.
    async fn refresh(&mut self) -> Result<(), End> {
        let now = OffsetDateTime::now_utc();
        let fresh = match &self.cred {
            Cred::Token(t) => {
                auth::authenticate_token(&self.state.pool, &self.state.keys, t, now).await
            }
            Cred::Session => {
                match streams::credential_alive(&self.state.pool, &self.principal).await {
                    Ok(true) => Ok(self.principal.clone()),
                    Ok(false) => Err(ApiError::unauthorized()),
                    Err(e) => Err(e),
                }
            }
        };
        match fresh {
            Ok(p) => {
                self.principal = p;
                Ok(())
            }
            Err(e) if e.status == 401 => Err(End::Credential(match self.cred {
                Cred::Token(_) => Closing::TokenRevoked,
                Cred::Session => Closing::SessionEnded,
            })),
            Err(e) => {
                tracing::warn!(error = %e.detail, "credential re-check failed");
                Ok(())
            }
        }
    }

    /// Send the new events of every subscription that was woken, in `seq` order.
    async fn drain(&mut self) -> Result<(), End> {
        let todo: Vec<Uuid> = self.dirty.drain().collect();
        for wo in todo {
            while let Some(cursor) = self.subs.get(&wo).map(|s| s.cursor) {
                let rows = match streams::next_events(&self.state.pool, &self.principal, wo, cursor)
                    .await
                {
                    Ok(r) => r,
                    Err(e) => {
                        tracing::warn!(error = %e.detail, "subscription query failed");
                        self.dirty.insert(wo); // try again at the next poll
                        break;
                    }
                };
                for r in &rows {
                    self.push(&ServerMessage::HistoryEvent {
                        work_order_id: wo.to_string(),
                        event: HistoryEventOut::from(r),
                    })?;
                    if let Some(s) = self.subs.get_mut(&wo) {
                        s.cursor = r.seq;
                    }
                }
                if (rows.len() as i64) < streams::PAGE {
                    break;
                }
            }
        }
        Ok(())
    }

    async fn on_text(&mut self, text: &str) -> Result<(), End> {
        let value: Value = match serde_json::from_str(text) {
            Ok(v) => v,
            Err(_) => {
                return self.push_error(
                    None,
                    &ApiError::new(Code::InvalidBody, "The message is not valid JSON."),
                );
            }
        };
        let id = value.get("id").and_then(Value::as_str).map(str::to_owned);
        let kind = value.get("type").and_then(Value::as_str).unwrap_or("");
        if !["subscribe", "unsubscribe", "command", "ping"].contains(&kind) {
            return self.push_error(
                id,
                &ApiError::new(
                    Code::InvalidBody,
                    "The message needs a `type`: subscribe, unsubscribe, command or ping.",
                ),
            );
        }
        let msg: ClientMessage = match serde_path_to_error::deserialize(value) {
            Ok(m) => m,
            Err(e) => {
                let pointer = format!("/{}", e.path().to_string().replace('.', "/"));
                return self.push_error(
                    id,
                    &ApiError::field(FieldError::new(
                        &pointer,
                        FieldCode::InvalidFormat,
                        e.inner().to_string(),
                    )),
                );
            }
        };
        match msg {
            ClientMessage::Ping(p) => self.push(&ServerMessage::Pong { id: p.id }),
            ClientMessage::Unsubscribe(u) => {
                if let Some(wo) = parse_id(&u.work_order_id) {
                    self.subs.remove(&wo);
                    self.dirty.remove(&wo);
                }
                self.push(&ServerMessage::Unsubscribed {
                    id: u.id,
                    work_order_id: u.work_order_id,
                })
            }
            ClientMessage::Subscribe(s) => {
                let r = self.subscribe(&s).await?;
                match r {
                    Ok(last_seq) => self.push(&ServerMessage::Subscribed {
                        id: s.id,
                        work_order_id: s.work_order_id,
                        last_seq,
                    }),
                    Err(e) => self.push_error(Some(s.id), &e),
                }
            }
            ClientMessage::Command(c) => self.command(*c).await,
        }
    }

    /// `Ok(Err(_))` is the client's error; `Err(_)` ends the connection.
    async fn subscribe(&mut self, s: &messages::Subscribe) -> Result<Result<i64, ApiError>, End> {
        if s.id.chars().count() > 64 {
            return Ok(Err(ApiError::field(FieldError::too_long("/id", "id", 64))));
        }
        let after = s.after_seq.unwrap_or(0);
        if after < 0 {
            return Ok(Err(ApiError::field(FieldError::out_of_range(
                "/after_seq",
                "after_seq must be 0 or more",
            ))));
        }
        let Some(wo) = parse_id(&s.work_order_id) else {
            return Ok(Err(ApiError::not_found()));
        };
        if !self.subs.contains_key(&wo) && self.subs.len() >= self.state.config.ws_max_subscriptions
        {
            return Ok(Err(ApiError::field(FieldError::out_of_range(
                "/work_order_id",
                format!(
                    "At most {} subscriptions per connection.",
                    self.state.config.ws_max_subscriptions
                ),
            ))));
        }
        let last = async {
            let mut conn = self.state.pool.acquire().await?;
            history::readable_last_seq(&mut conn, &self.principal, wo)
                .await?
                .ok_or_else(ApiError::not_found)
        }
        .await;
        Ok(last.inspect(|_| {
            self.subs.insert(wo, Subscription { cursor: after });
            self.dirty.insert(wo);
        }))
    }

    async fn command(&mut self, c: Command) -> Result<(), End> {
        self.refresh().await?;
        let id = c.id.clone();
        if id.chars().count() > 64 {
            return self.push_error(
                Some(id),
                &ApiError::field(FieldError::too_long("/id", "id", 64)),
            );
        }
        match self.run_command(c).await {
            Ok(data) => self.push(&ServerMessage::Result { id, data }),
            Err(e) => self.push_error(Some(id), &e),
        }
    }

    async fn run_command(&self, c: Command) -> Result<Value, ApiError> {
        let (state, p) = (&self.state, &self.principal);
        let key = c
            .idempotency_key
            .as_deref()
            .ok_or_else(|| {
                ApiError::new(
                    Code::IdempotencyKeyRequired,
                    "A command must carry an idempotency_key.",
                )
            })
            .and_then(|k| IdempotencyKey::parse(k, "idempotency_key"))?;
        let need = |v: &Option<String>, pointer: &str| -> Result<Uuid, ApiError> {
            let s = v
                .as_deref()
                .ok_or_else(|| ApiError::field(FieldError::required(pointer, &pointer[1..])))?;
            path_id(s)
        };
        let reply = match c.action {
            Action::Accept => {
                accept_cmd(
                    state,
                    p,
                    key,
                    Channel::Ws,
                    need(&c.work_item_id, "/work_item_id")?,
                )
                .await?
            }
            Action::Reject => {
                let id = need(&c.work_item_id, "/work_item_id")?;
                reject_cmd(
                    state,
                    p,
                    key,
                    Channel::Ws,
                    id,
                    RejectBody {
                        reason: c.reason.unwrap_or_default(),
                    },
                )
                .await?
            }
            Action::ChangeBudget => {
                let id = need(&c.work_item_id, "/work_item_id")?;
                let delta = c.delta_nano.ok_or_else(|| {
                    ApiError::field(FieldError::required("/delta_nano", "delta_nano"))
                })?;
                change_budget_cmd(
                    state,
                    p,
                    key,
                    Channel::Ws,
                    id,
                    crate::http::rest::work::BudgetBody { delta_nano: delta },
                )
                .await?
            }
            Action::ChangeWorkOrder => {
                let id = c.work_order_id.as_deref().ok_or_else(|| {
                    ApiError::field(FieldError::required("/work_order_id", "work_order_id"))
                })?;
                let ch = c.changes.unwrap_or_default();
                change_work_order_cmd(
                    state,
                    p,
                    key,
                    Channel::Ws,
                    id,
                    crate::http::rest::work::ChangeWorkOrderBody {
                        customer_id: ch.customer_id,
                        outcome_id: ch.outcome_id,
                        due_on: ch.due_on,
                    },
                )
                .await?
            }
            Action::Amend => {
                let id = need(&c.work_item_id, "/work_item_id")?;
                crate::http::rest::work::amend_cmd(
                    state,
                    p,
                    key,
                    Channel::Ws,
                    id,
                    crate::http::rest::work::AmendBody {
                        reply: c.reply.unwrap_or_default(),
                        title: c.title,
                        request: c.request,
                        acceptance: c.acceptance,
                    },
                )
                .await?
            }
            Action::Cancel => {
                let id = need(&c.work_item_id, "/work_item_id")?;
                crate::http::rest::work::cancel_cmd(
                    state,
                    p,
                    key,
                    Channel::Ws,
                    id,
                    crate::http::rest::work::CancelBody { reason: c.reason },
                )
                .await?
            }
            Action::AnswerQuestion => {
                let id = need(&c.question_id, "/question_id")?;
                crate::http::rest::questions::answer_cmd(
                    state,
                    p,
                    key,
                    Channel::Ws,
                    id,
                    crate::http::rest::questions::AnswerBody {
                        answer: c.answer.unwrap_or_default(),
                    },
                )
                .await?
            }
        };
        let stored = reply.0.response;
        if stored.status >= 400 {
            return Err(ApiError::from_stored(stored.status, stored.body));
        }
        Ok(stored.body.unwrap_or_else(|| json!({})))
    }
}

/// The Principal of the Session cookie (ADR-0011).
async fn session_principal(
    state: &AppState,
    headers: &HeaderMap,
    now: OffsetDateTime,
) -> Result<Principal, ApiError> {
    let access = super::pages::session::cookie_value(headers, super::pages::session::ACCESS)
        .ok_or_else(ApiError::unauthorized)?;
    crate::app::sessions::for_socket(&state.pool, &state.keys, access, now)
        .await?
        .map(|a| a.principal)
        .ok_or_else(ApiError::unauthorized)
}
