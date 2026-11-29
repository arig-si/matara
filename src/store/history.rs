//! History Events (SPEC §2.4, §6.2, ADR-0010). `append` is the only writer: it takes the `seq` counter row last
//! (ADR-0003 lock order), numbers the events gap-free in call order, and notifies listeners inside the
//! transaction, so a rolled-back transaction gives its numbers back and tells nobody.

use crate::{
    app::tx::Locks,
    domain::{ids::Uuid, principal::Principal},
    http::problem::ApiError,
    store::visibility::work_item_filter,
};
use serde_json::Value;
use sqlx::PgConnection;
use time::OffsetDateTime;

/// Who caused an event, with the name captured at write time (`actor_name`).
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum EventActor {
    User {
        id: Uuid,
        name: String,
    },
    ServiceAccount {
        id: Uuid,
        name: String,
    },
    /// A Station Worker: its Service Account and its Station (the name recorded is the Station's).
    StationWorker {
        service_account_id: Uuid,
        station_id: Uuid,
        station_name: String,
    },
    /// "Matara".
    System,
}

#[derive(Debug, Clone, PartialEq)]
pub struct NewEvent {
    pub at: OffsetDateTime,
    pub kind: &'static str,
    pub actor: EventActor,
    pub work_order_id: Uuid,
    pub work_item_id: Uuid,
    pub target_station_id: Option<Uuid>,
    pub target_floor_revision_id: Option<Uuid>,
    pub from_state: Option<&'static str>,
    pub to_state: Option<&'static str>,
    pub attempt: i32,
    pub detail: Value,
}

/// Insert `events` with consecutive seqs in the given order; returns the seqs. Takes the counter lock itself
/// (stage `HistorySeq`), so every other lock of the transaction MUST already be held. No events: no lock.
pub async fn append(
    conn: &mut PgConnection,
    locks: &mut Locks,
    events: &[NewEvent],
) -> Result<Vec<i64>, ApiError> {
    if events.is_empty() {
        return Ok(Vec::new());
    }
    let n = events.len() as i64;
    let first = locks.history_seq(conn).await? + 1;
    sqlx::query("UPDATE history_seq SET last = last + $1 WHERE id = 1")
        .bind(n)
        .execute(&mut *conn)
        .await?;
    let mut seqs = Vec::with_capacity(events.len());
    for (i, e) in events.iter().enumerate() {
        let seq = first + i as i64;
        let (kind, user, sa, station, name) = match &e.actor {
            EventActor::User { id, name } => ("user", Some(*id), None, None, name.as_str()),
            EventActor::ServiceAccount { id, name } => {
                ("service_account", None, Some(*id), None, name.as_str())
            }
            EventActor::StationWorker {
                service_account_id,
                station_id,
                station_name,
            } => (
                "service_account",
                None,
                Some(*service_account_id),
                Some(*station_id),
                station_name.as_str(),
            ),
            EventActor::System => ("system", None, None, None, "Matara"),
        };
        sqlx::query(
            "INSERT INTO history_events (seq, at, kind, actor_kind, actor_user_id, actor_service_account_id, \
                actor_station_id, actor_name, work_order_id, work_item_id, target_station_id, \
                target_floor_revision_id, from_state, to_state, attempt, detail) \
             VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12, $13, $14, $15, $16)",
        )
        .bind(seq)
        .bind(e.at)
        .bind(e.kind)
        .bind(kind)
        .bind(user)
        .bind(sa)
        .bind(station)
        .bind(name)
        .bind(e.work_order_id)
        .bind(e.work_item_id)
        .bind(e.target_station_id)
        .bind(e.target_floor_revision_id)
        .bind(e.from_state)
        .bind(e.to_state)
        .bind(e.attempt)
        .bind(&e.detail)
        .execute(&mut *conn)
        .await?;
        seqs.push(seq);
    }
    // One wake-up per Work Order, carrying its last seq; delivered only if the transaction commits.
    let mut last_per_order: Vec<(Uuid, i64)> = Vec::new();
    for (e, seq) in events.iter().zip(&seqs) {
        match last_per_order
            .iter_mut()
            .find(|(w, _)| *w == e.work_order_id)
        {
            Some(entry) => entry.1 = *seq,
            None => last_per_order.push((e.work_order_id, *seq)),
        }
    }
    for (wo, seq) in last_per_order {
        sqlx::query("SELECT pg_notify('matara_history', $1)")
            .bind(format!("{wo}:{seq}"))
            .execute(&mut *conn)
            .await?;
    }
    Ok(seqs)
}

// ------------------------------------------------------------------------------------------------ reads

/// One stored History Event, as served (SPEC §5.1 HistoryEvent).
#[derive(Debug, Clone, sqlx::FromRow)]
pub struct EventRow {
    pub seq: i64,
    pub at: OffsetDateTime,
    pub kind: String,
    pub actor_kind: String,
    pub actor_user_id: Option<Uuid>,
    pub actor_service_account_id: Option<Uuid>,
    pub actor_station_id: Option<Uuid>,
    pub actor_name: String,
    pub work_order_id: Uuid,
    pub work_item_id: Uuid,
    pub target_station_id: Option<Uuid>,
    pub target_floor_revision_id: Option<Uuid>,
    pub from_state: Option<String>,
    pub to_state: Option<String>,
    pub attempt: i32,
    pub detail: Value,
}

/// Which events of a Work Order a read selects. `after`/`before` are exclusive seq bounds.
#[derive(Debug, Clone, Default)]
pub struct EventQuery {
    pub after: i64,
    pub before: Option<i64>,
    pub kinds: Vec<String>,
    pub descending: bool,
    pub limit: i64,
}

/// The events of `work_order_id` that `principal` may read (the Work Item of each must be readable, SPEC §3.3),
/// in seq order (ascending unless `descending`). The History list, the SSE stream and every WebSocket
/// subscription use this one query (ADR-0010).
pub async fn events(
    conn: &mut PgConnection,
    principal: &Principal,
    work_order_id: Uuid,
    q: &EventQuery,
) -> Result<Vec<EventRow>, sqlx::Error> {
    let vis = work_item_filter(principal, "w", 5);
    let sql = format!(
        "SELECT h.seq, h.at, h.kind, h.actor_kind, h.actor_user_id, h.actor_service_account_id, h.actor_station_id, \
                h.actor_name, h.work_order_id, h.work_item_id, h.target_station_id, h.target_floor_revision_id, \
                h.from_state, h.to_state, h.attempt, h.detail \
         FROM history_events h JOIN work_items w ON w.id = h.work_item_id \
         WHERE h.work_order_id = $1 AND h.seq > $2 AND h.seq < $3 \
           AND (cardinality($4::text[]) = 0 OR h.kind = ANY($4)) AND {} \
         ORDER BY h.seq {} LIMIT {}",
        vis.sql,
        if q.descending { "DESC" } else { "ASC" },
        q.limit.max(1)
    );
    let mut query = sqlx::query_as(sqlx::AssertSqlSafe(sql))
        .bind(work_order_id)
        .bind(q.after)
        .bind(q.before.unwrap_or(i64::MAX))
        .bind(q.kinds.clone());
    for v in &vis.values {
        query = query.bind(*v);
    }
    query.fetch_all(conn).await
}

/// The latest seq of `work_order_id` visible to `principal` (0 when none), and whether the Work Order exists with at
/// least one readable Work Item (`None` otherwise: the caller answers 404).
pub async fn readable_last_seq(
    conn: &mut PgConnection,
    principal: &Principal,
    work_order_id: Uuid,
) -> Result<Option<i64>, sqlx::Error> {
    let vis = work_item_filter(principal, "w", 2);
    let sql = format!(
        "SELECT (SELECT max(h.seq) FROM history_events h JOIN work_items w ON w.id = h.work_item_id \
                 WHERE h.work_order_id = $1 AND {v}), \
                EXISTS (SELECT 1 FROM work_items w WHERE w.work_order_id = $1 AND {v})",
        v = vis.sql
    );
    let mut query =
        sqlx::query_as::<_, (Option<i64>, bool)>(sqlx::AssertSqlSafe(sql)).bind(work_order_id);
    for v in &vis.values {
        query = query.bind(*v);
    }
    let (last, readable) = query.fetch_one(conn).await?;
    Ok(readable.then_some(last.unwrap_or(0)))
}
