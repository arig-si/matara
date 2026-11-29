//! Background jobs started at boot.

use crate::{app::responding, domain::responding::Times, store::idempotency};
use sqlx::PgPool;
use std::time::Duration;
use time::OffsetDateTime;
use tokio::{sync::watch, task::JoinHandle};

pub const PURGE_INTERVAL: Duration = Duration::from_secs(10 * 60);

/// Delete expired idempotency keys every 10 minutes (ADR-0006) until `shutdown` flips to true.
pub fn spawn_idempotency_purge(
    pool: PgPool,
    mut shutdown: watch::Receiver<bool>,
) -> JoinHandle<()> {
    tokio::spawn(async move {
        let mut tick = tokio::time::interval(PURGE_INTERVAL);
        loop {
            tokio::select! {
                _ = tick.tick() => match idempotency::purge_expired(&pool, OffsetDateTime::now_utc()).await {
                    Ok(0) => {}
                    Ok(n) => tracing::info!(deleted = n, "expired idempotency keys purged"),
                    Err(e) => tracing::warn!(error = %e, "idempotency purge failed"),
                },
                _ = shutdown.changed() => break,
            }
        }
    })
}

/// Apply the rule of whether runners respond (ADR-0026) every `t.sweep_every()`, first once Matara has listened for
/// `t.link_silent_after()` (before that it cannot have heard any floor-services), until `shutdown` flips to true.
pub fn spawn_responding_sweep(
    pool: PgPool,
    t: Times,
    mut shutdown: watch::Receiver<bool>,
) -> JoinHandle<()> {
    tokio::spawn(async move {
        let std = |d: time::Duration| Duration::try_from(d).unwrap_or(Duration::from_secs(1));
        let start = tokio::time::Instant::now() + std(t.link_silent_after());
        let mut tick = tokio::time::interval_at(start, std(t.sweep_every()));
        tick.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Delay);
        loop {
            tokio::select! {
                _ = tick.tick() => if let Err(e) = responding::sweep(&pool, t, OffsetDateTime::now_utc()).await {
                    tracing::warn!(error = ?e, "the sweep of runners that do not respond failed");
                },
                _ = shutdown.changed() => break,
            }
        }
    })
}
