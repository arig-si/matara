//! Whether runners respond (ADR-0026): the heartbeats Matara hears, and the sweep that applies the one rule of
//! `domain::responding` to what it heard, records what it finds and asks for a new run.

use super::{
    grants, run,
    tx::{self, Locks},
    work::ev,
};
use crate::{
    domain::{
        grant::Purpose,
        ids::Uuid,
        policy::{self, Action},
        principal::Principal,
        responding::{self, Verdict},
        time as wire_time,
    },
    http::problem::ApiError,
    store::{floors, history::EventActor, responding as store, work as items},
};
use serde_json::json;
use sqlx::{PgConnection, PgPool};
use time::OffsetDateTime;

/// A runner floor-services heard from since its last heartbeat, and the run it named.
#[derive(Debug, Clone, Copy)]
pub struct Heard {
    pub work_item_id: Uuid,
    pub run: Option<i32>,
}

/// At most this many runners in one heartbeat.
pub const RUNNERS_MAX: usize = 10_000;

/// The Floor's floor-services is alive, and these runners beat to it since its last heartbeat. By the account that
/// serves the Floor, as itself: one credential and one path for both facts, so "floor-services was heard" and
/// "its runners were heard" cannot come apart. One statement, on tables no lock of a Floor or a Work Order holds.
/// A listed item not of the Floor, finished, or of an older run than its `actual.run` is ignored. Writes no
/// History. The items taken.
pub async fn floor_heartbeat(
    conn: &mut PgConnection,
    t: responding::Times,
    p: &Principal,
    floor: Uuid,
    runners: &[Heard],
    at: OffsetDateTime,
) -> Result<Vec<Uuid>, ApiError> {
    if floors::get_floor(conn, floor).await?.is_none() {
        return Err(ApiError::not_found());
    }
    let serves_floor = grants::holds(conn, p, floor, Purpose::Serves).await?;
    if !policy::authorize(p, &Action::FloorHeartbeat { serves_floor }).is_allowed() {
        return Err(ApiError::forbidden(
            "The credential does not allow saying that this Floor's floor-services is alive: only the account that serves the Floor may.",
        ));
    }
    let ids: Vec<Uuid> = runners.iter().map(|r| r.work_item_id).collect();
    let runs: Vec<Option<i32>> = runners.iter().map(|r| r.run).collect();
    Ok(store::beat(conn, t, floor, at, &ids, &runs).await?)
}

/// One sweep at `now`: Floors whose floor-services went silent are recorded down; each runner the rule finds not
/// responding is recorded so, with a new run asked for, under its Work Order's lock and judged again there; runs
/// heard long enough have their silences forgotten. Returns how many runners were found not responding.
pub async fn sweep(
    pool: &PgPool,
    t: responding::Times,
    now: OffsetDateTime,
) -> Result<usize, ApiError> {
    let down = tx::run(pool, move |conn| {
        Box::pin(async move { Ok(store::mark_links_down(conn, t, now).await?) })
    })
    .await?;
    for f in down {
        tracing::warn!(floor = %f, "Matara has not heard the Floor's floor-services for a while: the Floor's link is down, and none of its runners is judged until it is heard again");
    }
    let mut conn = pool.acquire().await?;
    let found: Vec<(Uuid, Uuid)> = store::candidates(&mut conn)
        .await?
        .into_iter()
        .filter(|c| responding::judge(t, &c.facts(), now) == Verdict::NotResponding)
        .map(|c| (c.id, c.work_order_id))
        .collect();
    drop(conn);
    let mut n = 0;
    // one item's failure is logged and the others are still judged
    for (id, order) in found {
        match judge_one(pool, t, id, order, now).await {
            Ok(true) => n += 1,
            Ok(false) => {}
            Err(e) => {
                tracing::warn!(work_item = %id, error = ?e, "could not record that the runner does not respond; tried again next sweep")
            }
        }
    }
    let tidy = tx::run(pool, move |conn| {
        Box::pin(async move {
            store::clear_findings(conn).await?;
            Ok(store::forget_silences(conn, t, now).await?)
        })
    })
    .await;
    if let Err(e) = tidy {
        tracing::warn!(error = ?e, "could not clear findings or forget silences; tried again next sweep");
    }
    Ok(n)
}

/// One item found not responding by the unlocked read, judged again in its own transaction under its Work Order's
/// lock (a beat may have come in between): whether a new run was asked for.
pub async fn judge_one(
    pool: &PgPool,
    t: responding::Times,
    id: Uuid,
    order: Uuid,
    now: OffsetDateTime,
) -> Result<bool, ApiError> {
    tx::run(pool, move |conn| {
        Box::pin(async move { not_responding(conn, t, id, order, now).await })
    })
    .await
}

/// Under the Work Order lock: judged again, and if still not responding, recorded with a `not_responding` History
/// Event, a new run asked for, and `wanted` worked out again (which may hold the item).
async fn not_responding(
    conn: &mut PgConnection,
    t: responding::Times,
    id: Uuid,
    order: Uuid,
    now: OffsetDateTime,
) -> Result<bool, ApiError> {
    let mut locks = Locks::new();
    locks.work_orders(conn, &[order]).await?;
    let Some(c) = store::candidate(conn, id).await? else {
        return Ok(false);
    };
    if responding::judge(t, &c.facts(), now) != Verdict::NotResponding {
        return Ok(false);
    }
    let item = items::get_item(conn, id)
        .await?
        .ok_or_else(ApiError::internal)?;
    store::ask_new_run(conn, t, id, now).await?;
    let mut e = ev(now, "not_responding", &EventActor::System, &item);
    e.target_station_id = Some(item.supplying_station_id);
    e.detail = json!({
        "run": item.actual_run,
        "heard_at": c.heard_at.map(wire_time::format),
        "wanted_run": item.actual_run + 1,
        "silences": item.silences + 1,
    });
    run::append(conn, &mut locks, &[e]).await?;
    tracing::warn!(work_item = %id, run = item.actual_run, "the runner has not responded: a new run is asked for");
    Ok(true)
}
