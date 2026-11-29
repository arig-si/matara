//! What SSE and WebSocket share (ADR-0010, ADR-0011): one `LISTEN` task per process fanned out through broadcast
//! channels, the catch-up cursor loop, and the credential liveness check.
//!
//! The database is the only source of events: a wake-up only tells a stream to run its query again, so a lost or
//! lagged notification delays delivery but never loses or repeats an event.

use crate::{
    domain::{
        ids::Uuid,
        principal::{Credential, Principal},
    },
    http::problem::ApiError,
    store::history::{self, EventQuery, EventRow},
};
use sqlx::{PgPool, postgres::PgListener};
use std::{
    sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
    },
    time::Duration,
};
use time::OffsetDateTime;
use tokio::sync::{broadcast, watch};

/// Rows fetched per catch-up query.
pub const PAGE: i64 = 500;

/// A hint that events may be waiting.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Wake {
    /// A commit wrote events of this Work Order.
    Order(Uuid),
    /// The listener (re)connected or lagged: everything must look again.
    All,
}

pub struct Hub {
    pool: PgPool,
    history: broadcast::Sender<Wake>,
    /// Any credential revocation: streams re-check their own credential.
    revoked: broadcast::Sender<()>,
    started: AtomicBool,
    shutdown: watch::Sender<bool>,
}

impl Hub {
    pub fn new(pool: PgPool) -> Arc<Hub> {
        Arc::new(Hub {
            pool,
            history: broadcast::channel(1024).0,
            revoked: broadcast::channel(256).0,
            started: AtomicBool::new(false),
            shutdown: watch::channel(false).0,
        })
    }

    /// Wake-ups for History writes. Starts the listener on first use.
    pub fn history(self: &Arc<Self>) -> broadcast::Receiver<Wake> {
        let rx = self.history.subscribe();
        self.ensure_started();
        rx
    }

    /// Credential revocations.
    pub fn revocations(self: &Arc<Self>) -> broadcast::Receiver<()> {
        let rx = self.revoked.subscribe();
        self.ensure_started();
        rx
    }

    /// Resolves (and stays resolved) once the server shuts down.
    pub fn shutdown_signal(&self) -> watch::Receiver<bool> {
        self.shutdown.subscribe()
    }

    /// Tell every stream to close with `server_shutdown`.
    pub fn shutdown(&self) {
        let _ = self.shutdown.send(true);
    }

    fn ensure_started(self: &Arc<Self>) {
        if !self.started.swap(true, Ordering::SeqCst) {
            tokio::spawn(self.clone().listen());
        }
    }

    async fn listen(self: Arc<Self>) {
        loop {
            match PgListener::connect_with(&self.pool).await {
                Ok(mut l) => {
                    if l.listen_all(["matara_history", crate::store::tokens::REVOKED_CHANNEL])
                        .await
                        .is_ok()
                    {
                        // anything written while we were not listening is found by the queries
                        let _ = self.history.send(Wake::All);
                        let _ = self.revoked.send(());
                        loop {
                            match l.recv().await {
                                Ok(n) if n.channel() == "matara_history" => {
                                    let wake = n
                                        .payload()
                                        .split_once(':')
                                        .and_then(|(wo, _)| crate::domain::ids::parse_id(wo))
                                        .map_or(Wake::All, Wake::Order);
                                    let _ = self.history.send(wake);
                                }
                                Ok(_) => {
                                    let _ = self.revoked.send(());
                                }
                                Err(e) => {
                                    tracing::warn!(error = %e, "notification listener lost");
                                    break;
                                }
                            }
                        }
                    }
                }
                Err(e) => tracing::warn!(error = %e, "notification listener cannot connect"),
            }
            tokio::time::sleep(Duration::from_secs(1)).await;
        }
    }
}

/// Why a stream ended on the server's side.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Closing {
    TokenRevoked,
    SessionEnded,
    ServerShutdown,
}

impl Closing {
    pub fn reason(self) -> &'static str {
        match self {
            Closing::TokenRevoked => "token_revoked",
            Closing::SessionEnded => "session_ended",
            Closing::ServerShutdown => "server_shutdown",
        }
    }

    pub fn for_credential(c: &Credential) -> Closing {
        match c {
            Credential::Token { .. } => Closing::TokenRevoked,
            _ => Closing::SessionEnded,
        }
    }
}

/// Whether the credential of `principal` still stands (token not revoked or expired, holder active).
pub async fn credential_alive(pool: &PgPool, principal: &Principal) -> Result<bool, ApiError> {
    let mut conn = pool.acquire().await?;
    match &principal.credential {
        Credential::Token { id, .. } => {
            Ok(crate::store::tokens::alive(&mut conn, *id, OffsetDateTime::now_utc()).await?)
        }
        other => crate::app::auth::session_alive(&mut conn, other, OffsetDateTime::now_utc()).await,
    }
}

/// The next readable events after `cursor` (at most `PAGE`), and the new cursor. Rows the Actor may not read are
/// absent from the result but the cursor is advanced over them by the `seq` of the last row only: they cost one
/// more query, never a skipped event, because the query itself filters.
pub async fn next_events(
    pool: &PgPool,
    principal: &Principal,
    work_order_id: Uuid,
    cursor: i64,
) -> Result<Vec<EventRow>, ApiError> {
    let mut conn = pool.acquire().await?;
    Ok(history::events(
        &mut conn,
        principal,
        work_order_id,
        &EventQuery {
            after: cursor,
            limit: PAGE,
            ..EventQuery::default()
        },
    )
    .await?)
}
