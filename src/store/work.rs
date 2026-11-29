//! Work Items, verifies, Rejections, Attachments and Spend Reports (SPEC §2.3, §5.5). Writers expect the caller
//! to hold the locks of ADR-0003 (`app::tx::Locks`); nothing here locks.

use crate::{
    domain::{
        ids::Uuid,
        policy::{self, Action, Read},
        principal::{ActorRef, Principal},
        run::{Actual, HoldKind, SessionStatus, Wanted, WantedReason},
        station::Profile,
    },
    http::{extract::Page, problem::ApiError},
    store::{
        keyset,
        page::{self, Paged},
        visibility::work_item_filter,
    },
};
use serde_json::{Value, json};
use sqlx::{AssertSqlSafe, FromRow, PgConnection};
use time::{Date, OffsetDateTime};

// ---------------------------------------------------------------- Work Items

#[derive(Debug, Clone, FromRow)]
pub struct ItemRow {
    pub id: Uuid,
    pub work_order_id: Uuid,
    pub parent_id: Option<Uuid>,
    pub depth: i32,
    pub path: Vec<Uuid>,
    pub title: String,
    pub request: String,
    pub acceptance: Option<String>,
    pub customer_station_id: Option<Uuid>,
    pub supplying_station_id: Uuid,
    pub budget_nano: i64,
    pub state: String,
    pub attempt: i32,
    pub result: Option<String>,
    pub own_spend_nano: i64,
    pub spent_nano: i64,
    pub state_changed_at: OffsetDateTime,
    pub floor_id: Option<Uuid>,
    pub floor_revision_id: Option<Uuid>,
    pub submitted_by_user_id: Option<Uuid>,
    pub submitted_by_service_account_id: Option<Uuid>,
    pub customer_user_id: Option<Uuid>,
    pub outcome_id: Option<Uuid>,
    pub due_on: Option<Date>,
    pub profile: Option<String>,
    pub cursor: i64,
    pub commitment: Option<String>,
    pub push_back_round: i32,
    pub handoff_rounds: i32,
    pub created_at: OffsetDateTime,
    pub updated_at: OffsetDateTime,
    pub children_count: i64,
    pub accepted_children_count: i64,
    pub cancelled_children_count: i64,
    /// Work Orders only.
    pub descendants_count: Option<i64>,
    pub verifies_ids: Vec<Uuid>,
    /// The run record (ADR-0022).
    pub wanted: String,
    pub wanted_question_id: Option<Uuid>,
    pub wanted_since: OffsetDateTime,
    /// Why `wanted` is not `running` (`domain::run::WantedReason`); `None` while it is `running` or `stopped`.
    pub wanted_reason: Option<String>,
    /// The hold (ADR-0023): `gave_up` or `crashes`, with the text that tells why; cleared only by an explicit act.
    pub held_kind: Option<String>,
    pub held_detail: Option<String>,
    pub held_cleared_at: Option<OffsetDateTime>,
    pub held_crash_base: i32,
    pub actual: Option<String>,
    pub actual_waiting_for: Option<String>,
    pub actual_reason: Option<String>,
    pub actual_since: Option<OffsetDateTime>,
    pub actual_crashes: i32,
    pub actual_run: i32,
    /// The session record (ADR-0023); `session_status` is `None` until the runner reports.
    pub session_status: Option<String>,
    pub session_waiting_for: Option<String>,
    pub session_until: Option<OffsetDateTime>,
    pub session_reason: Option<String>,
    pub session_retry: Option<i32>,
    pub session_retries: Option<i32>,
    pub session_turn: Option<i32>,
    pub session_run: Option<i32>,
    pub session_since: Option<OffsetDateTime>,
    /// Whether the runner responds (ADR-0026): its last heartbeat, and Matara's finding that it went silent.
    pub heard_at: Option<OffsetDateTime>,
    pub heard_run: Option<i32>,
    pub not_responding_at: Option<OffsetDateTime>,
    pub not_responding_run: Option<i32>,
    pub not_responding_heard_at: Option<OffsetDateTime>,
    pub wanted_run: i32,
    pub silences: i32,
}

const ITEM_SELECT: &str = "SELECT w.id, w.work_order_id, w.parent_id, w.depth, w.path, w.title, w.request, \
    w.acceptance, w.customer_station_id, w.supplying_station_id, w.budget_nano, w.state, w.attempt, w.result, \
    w.own_spend_nano, w.spent_nano, w.state_changed_at, w.floor_id, w.floor_revision_id, \
    w.submitted_by_user_id, w.submitted_by_service_account_id, w.customer_user_id, w.outcome_id, w.due_on, \
    w.profile, w.cursor, w.commitment, w.push_back_round, \
    (SELECT r.handoff_rounds FROM work_items o JOIN floor_revisions r ON r.id = o.floor_revision_id \
       WHERE o.id = w.work_order_id) AS handoff_rounds, \
    w.created_at, w.updated_at, \
    (SELECT count(*) FROM work_items c WHERE c.parent_id = w.id) AS children_count, \
    (SELECT count(*) FROM work_items c WHERE c.parent_id = w.id AND c.state = 'accepted') AS accepted_children_count, \
    (SELECT count(*) FROM work_items c WHERE c.parent_id = w.id AND c.state = 'cancelled') AS cancelled_children_count, \
    CASE WHEN w.parent_id IS NULL THEN (SELECT count(*) FROM work_items d WHERE d.work_order_id = w.id AND d.id <> w.id) END AS descendants_count, \
    ARRAY(SELECT v.verified_id FROM work_item_verifies v WHERE v.verifier_id = w.id ORDER BY v.verified_id) AS verifies_ids, \
    w.wanted, w.wanted_question_id, w.wanted_since, w.wanted_reason, w.held_kind, w.held_detail, \
    w.held_cleared_at, w.held_crash_base, w.actual, w.actual_waiting_for, w.actual_reason, w.actual_since, \
    w.actual_crashes, w.actual_run, w.session_status, w.session_waiting_for, w.session_until, w.session_reason, \
    w.session_retry, w.session_retries, w.session_turn, w.session_run, w.session_since, \
    (SELECT h.at FROM runners_heard h WHERE h.work_item_id = w.id) AS heard_at, \
    (SELECT h.run FROM runners_heard h WHERE h.work_item_id = w.id) AS heard_run, \
    w.not_responding_at, w.not_responding_run, w.not_responding_heard_at, w.wanted_run, w.silences \
    FROM work_items w ";

pub async fn get_item(conn: &mut PgConnection, id: Uuid) -> Result<Option<ItemRow>, sqlx::Error> {
    sqlx::query_as(AssertSqlSafe(format!("{ITEM_SELECT}WHERE w.id = $1")))
        .bind(id)
        .fetch_optional(conn)
        .await
}

/// The Floor of a Work Order (children carry none: theirs is their Work Order's).
pub async fn work_order_floor(
    conn: &mut PgConnection,
    work_order_id: Uuid,
) -> Result<Option<Uuid>, sqlx::Error> {
    Ok(
        sqlx::query_scalar::<_, Option<Uuid>>("SELECT floor_id FROM work_items WHERE id = $1")
            .bind(work_order_id)
            .fetch_optional(conn)
            .await?
            .flatten(),
    )
}

/// The item if `principal` may read it (SPEC §3.3), else `None`.
pub async fn get_visible(
    conn: &mut PgConnection,
    principal: &Principal,
    id: Uuid,
) -> Result<Option<ItemRow>, sqlx::Error> {
    let f = work_item_filter(principal, "w", 2);
    let mut q = sqlx::query_as(AssertSqlSafe(format!(
        "{ITEM_SELECT}WHERE w.id = $1 AND {}",
        f.sql
    )))
    .bind(id);
    for v in &f.values {
        q = q.bind(*v);
    }
    q.fetch_optional(conn).await
}

/// The Work Order `id` (its root item) if `principal` may read it by id (domain §8.2): everyone who reads Work reads
/// it, and a Station Worker reads it when it may read any Work Item of that Work Order. `None` for an id that is not
/// a Work Order or that the principal may not read.
pub async fn get_readable_work_order(
    conn: &mut PgConnection,
    principal: &Principal,
    id: Uuid,
) -> Result<Option<ItemRow>, sqlx::Error> {
    let Some(row) = get_item(&mut *conn, id)
        .await?
        .filter(|r| r.parent_id.is_none())
    else {
        return Ok(None);
    };
    let f = work_item_filter(principal, "x", 2);
    let mut q = sqlx::query_scalar::<_, bool>(AssertSqlSafe(format!(
        "SELECT EXISTS (SELECT 1 FROM work_items x WHERE x.work_order_id = $1 AND {})",
        f.sql
    )))
    .bind(id);
    for v in &f.values {
        q = q.bind(*v);
    }
    let reads_an_item = q.fetch_one(conn).await?;
    let read = Action::Read(Read::WorkOrder { reads_an_item });
    Ok(policy::authorize(principal, &read)
        .is_allowed()
        .then_some(row))
}

/// Visible items by id, for reference checks; ids that are missing or unreadable are absent.
pub async fn visible_items(
    conn: &mut PgConnection,
    principal: &Principal,
    ids: &[Uuid],
) -> Result<Vec<ItemRow>, sqlx::Error> {
    let f = work_item_filter(principal, "w", 2);
    let mut q = sqlx::query_as(AssertSqlSafe(format!(
        "{ITEM_SELECT}WHERE w.id = ANY($1) AND {}",
        f.sql
    )))
    .bind(ids.to_vec());
    for v in &f.values {
        q = q.bind(*v);
    }
    q.fetch_all(conn).await
}

pub struct NewItem<'a> {
    pub id: Uuid,
    pub work_order_id: Uuid,
    pub parent_id: Option<Uuid>,
    pub depth: i32,
    pub path: &'a [Uuid],
    pub title: &'a str,
    pub request: &'a str,
    pub acceptance: Option<&'a str>,
    pub customer_station_id: Option<Uuid>,
    pub supplying_station_id: Uuid,
    pub budget_nano: i64,
    pub state: &'a str,
    pub floor_id: Option<Uuid>,
    pub floor_revision_id: Option<Uuid>,
    pub submitted_by: Option<ActorRef>,
    pub customer_user_id: Option<Uuid>,
    pub outcome_id: Option<Uuid>,
    pub due_on: Option<Date>,
    pub created_by_service_account_id: Option<Uuid>,
    pub profile: Option<&'a str>,
    /// What is wanted of its runner at creation (`domain::run::wanted`).
    pub wanted: Wanted,
    pub at: OffsetDateTime,
}

pub async fn insert_item(conn: &mut PgConnection, n: &NewItem<'_>) -> Result<(), sqlx::Error> {
    let (by_user, by_sa) = match n.submitted_by {
        Some(ActorRef::User(id)) => (Some(id), None),
        Some(ActorRef::ServiceAccount(id)) => (None, Some(id)),
        None => (None, None),
    };
    sqlx::query(
        "INSERT INTO work_items (id, work_order_id, parent_id, depth, path, title, request, acceptance, \
            customer_station_id, supplying_station_id, budget_nano, state, state_changed_at, floor_id, \
            floor_revision_id, submitted_by_user_id, submitted_by_service_account_id, customer_user_id, \
            outcome_id, due_on, created_by_service_account_id, profile, created_at, updated_at, wanted, wanted_since) \
         VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12, $13, $14, $15, $16, $17, $18, $19, $20, $21, $22, $13, $13, $23, $13)",
    )
    .bind(n.id)
    .bind(n.work_order_id)
    .bind(n.parent_id)
    .bind(n.depth)
    .bind(n.path.to_vec())
    .bind(n.title)
    .bind(n.request)
    .bind(n.acceptance)
    .bind(n.customer_station_id)
    .bind(n.supplying_station_id)
    .bind(n.budget_nano)
    .bind(n.state)
    .bind(n.at)
    .bind(n.floor_id)
    .bind(n.floor_revision_id)
    .bind(by_user)
    .bind(by_sa)
    .bind(n.customer_user_id)
    .bind(n.outcome_id)
    .bind(n.due_on)
    .bind(n.created_by_service_account_id)
    .bind(n.profile)
    .bind(n.wanted.as_str())
    .execute(conn)
    .await?;
    Ok(())
}

pub async fn insert_verifies(
    conn: &mut PgConnection,
    verifier: Uuid,
    verified: &[Uuid],
) -> Result<(), sqlx::Error> {
    sqlx::query(
        "INSERT INTO work_item_verifies (verifier_id, verified_id) SELECT $1, v FROM unnest($2::uuid[]) AS v",
    )
    .bind(verifier)
    .bind(verified.to_vec())
    .execute(conn)
    .await?;
    Ok(())
}

pub async fn set_state(
    conn: &mut PgConnection,
    id: Uuid,
    state: &str,
    at: OffsetDateTime,
) -> Result<(), sqlx::Error> {
    sqlx::query(
        "UPDATE work_items SET state = $2, state_changed_at = $3, updated_at = $3 WHERE id = $1",
    )
    .bind(id)
    .bind(state)
    .bind(at)
    .execute(conn)
    .await?;
    Ok(())
}

/// T4: store the result and move to `in_review`.
pub async fn set_returned(
    conn: &mut PgConnection,
    id: Uuid,
    result: &str,
    at: OffsetDateTime,
) -> Result<(), sqlx::Error> {
    sqlx::query(
        "UPDATE work_items SET state = 'in_review', result = $2, state_changed_at = $3, updated_at = $3 WHERE id = $1",
    )
    .bind(id)
    .bind(result)
    .bind(at)
    .execute(conn)
    .await?;
    Ok(())
}

/// T6: back to `in_work` with the next attempt.
pub async fn set_rejected(
    conn: &mut PgConnection,
    id: Uuid,
    at: OffsetDateTime,
) -> Result<(), sqlx::Error> {
    sqlx::query(
        "UPDATE work_items SET state = 'in_work', attempt = attempt + 1, state_changed_at = $2, updated_at = $2 WHERE id = $1",
    )
    .bind(id)
    .bind(at)
    .execute(conn)
    .await?;
    Ok(())
}

/// Commit: keep the understanding and move to `state` (`in_work`).
pub async fn set_committed(
    conn: &mut PgConnection,
    id: Uuid,
    state: &str,
    understanding: &str,
    at: OffsetDateTime,
) -> Result<(), sqlx::Error> {
    sqlx::query(
        "UPDATE work_items SET state = $2, commitment = $3, state_changed_at = $4, updated_at = $4 WHERE id = $1",
    )
    .bind(id)
    .bind(state)
    .bind(understanding)
    .bind(at)
    .execute(conn)
    .await?;
    Ok(())
}

/// Push back: `pushed_back`, one more round used.
pub async fn set_pushed_back(
    conn: &mut PgConnection,
    id: Uuid,
    at: OffsetDateTime,
) -> Result<(), sqlx::Error> {
    sqlx::query(
        "UPDATE work_items SET state = 'pushed_back', push_back_round = push_back_round + 1, \
         state_changed_at = $2, updated_at = $2 WHERE id = $1",
    )
    .bind(id)
    .bind(at)
    .execute(conn)
    .await?;
    Ok(())
}

pub struct Amendment<'a> {
    pub title: Option<&'a str>,
    pub request: Option<&'a str>,
    pub acceptance: Option<&'a str>,
    pub state: &'a str,
    pub reset_rounds: bool,
}

/// Amend: change the given fields, move to `state`; a reset clears the rounds used and the commitment.
pub async fn set_amended(
    conn: &mut PgConnection,
    id: Uuid,
    a: &Amendment<'_>,
    at: OffsetDateTime,
) -> Result<(), sqlx::Error> {
    sqlx::query(
        "UPDATE work_items SET title = COALESCE($2, title), request = COALESCE($3, request), \
         acceptance = COALESCE($4, acceptance), \
         state_changed_at = CASE WHEN state = $5 THEN state_changed_at ELSE $7 END, state = $5, \
         push_back_round = CASE WHEN $6 THEN 0 ELSE push_back_round END, \
         commitment = CASE WHEN $6 THEN NULL ELSE commitment END, updated_at = $7 WHERE id = $1",
    )
    .bind(id)
    .bind(a.title)
    .bind(a.request)
    .bind(a.acceptance)
    .bind(a.state)
    .bind(a.reset_rounds)
    .bind(at)
    .execute(conn)
    .await?;
    Ok(())
}

pub async fn set_cursor(conn: &mut PgConnection, id: Uuid, cursor: i64) -> Result<(), sqlx::Error> {
    sqlx::query("UPDATE work_items SET cursor = $2 WHERE id = $1")
        .bind(id)
        .bind(cursor)
        .execute(conn)
        .await?;
    Ok(())
}

/// What decides `wanted` (ADR-0022, ADR-0023), read under the Work Order lock.
#[derive(Debug, Clone, FromRow)]
pub struct WantedInputs {
    pub work_order_id: Uuid,
    pub supplying_station_id: Uuid,
    pub attempt: i32,
    pub state: String,
    pub wanted: String,
    pub wanted_question_id: Option<Uuid>,
    pub wanted_reason: Option<String>,
    pub wanted_since: OffsetDateTime,
    /// The oldest open Question the item's supplier asked about it and waits on.
    pub waited_question_id: Option<Uuid>,
    pub held_kind: Option<String>,
    pub held_detail: Option<String>,
    pub held_cleared_at: Option<OffsetDateTime>,
    pub held_crash_base: i32,
    pub actual_crashes: i32,
    pub actual_reason: Option<String>,
    pub session_status: Option<String>,
    pub session_since: Option<OffsetDateTime>,
    pub session_reason: Option<String>,
    pub silences: i32,
    /// The silence, in seconds, the last finding that the runner did not respond was judged by.
    pub not_responding_after: Option<i32>,
}

pub async fn wanted_inputs(
    conn: &mut PgConnection,
    id: Uuid,
) -> Result<Option<WantedInputs>, sqlx::Error> {
    sqlx::query_as(
        "SELECT w.work_order_id, w.supplying_station_id, w.attempt, w.state, w.wanted, w.wanted_question_id, \
            w.wanted_reason, w.wanted_since, \
            (SELECT q.id FROM questions q WHERE q.work_item_id = w.id AND q.state = 'open' AND q.wait \
               AND q.asked_by_station_id = w.supplying_station_id ORDER BY q.created_at, q.id LIMIT 1) \
              AS waited_question_id, \
            w.held_kind, w.held_detail, w.held_cleared_at, w.held_crash_base, w.actual_crashes, w.actual_reason, \
            w.session_status, w.session_since, w.session_reason, w.silences, w.not_responding_after \
         FROM work_items w WHERE w.id = $1",
    )
    .bind(id)
    .fetch_optional(conn)
    .await
}

pub async fn set_wanted(
    conn: &mut PgConnection,
    id: Uuid,
    wanted: Wanted,
    question: Option<Uuid>,
    reason: Option<WantedReason>,
    at: OffsetDateTime,
) -> Result<(), sqlx::Error> {
    sqlx::query(
        "UPDATE work_items SET wanted = $2, wanted_question_id = $3, wanted_reason = $4, wanted_since = $5 \
         WHERE id = $1",
    )
    .bind(id)
    .bind(wanted.as_str())
    .bind(question)
    .bind(reason.map(WantedReason::as_str))
    .bind(at)
    .execute(conn)
    .await?;
    Ok(())
}

/// What `set_hold` stores: the hold (or none), when the last explicit act was and the crash count then.
pub struct HoldWrite<'a> {
    pub kind: Option<HoldKind>,
    pub detail: Option<&'a str>,
    pub cleared_at: Option<OffsetDateTime>,
    pub crash_base: i32,
    pub silences: i32,
}

pub async fn set_hold(
    conn: &mut PgConnection,
    id: Uuid,
    h: &HoldWrite<'_>,
) -> Result<(), sqlx::Error> {
    sqlx::query(
        "UPDATE work_items SET held_kind = $2, held_detail = $3, held_cleared_at = $4, held_crash_base = $5, \
         silences = $6 WHERE id = $1",
    )
    .bind(id)
    .bind(h.kind.map(HoldKind::as_str))
    .bind(h.detail)
    .bind(h.cleared_at)
    .bind(h.crash_base)
    .bind(h.silences)
    .execute(conn)
    .await?;
    Ok(())
}

/// What `set_actual` stores besides the value: `crashes` and `run` are left as they are when `None`.
pub struct ActualWrite<'a> {
    pub value: Actual,
    pub waiting_for: Option<&'a str>,
    pub reason: Option<&'a str>,
    pub crashes: Option<i32>,
    pub run: Option<i32>,
}

pub async fn set_actual(
    conn: &mut PgConnection,
    id: Uuid,
    w: &ActualWrite<'_>,
    at: OffsetDateTime,
) -> Result<(), sqlx::Error> {
    sqlx::query(
        "UPDATE work_items SET actual = $2, actual_waiting_for = $3, actual_reason = $4, actual_since = $5, \
         actual_crashes = COALESCE($6, actual_crashes), actual_run = COALESCE($7, actual_run) WHERE id = $1",
    )
    .bind(id)
    .bind(w.value.as_str())
    .bind(w.waiting_for)
    .bind(w.reason)
    .bind(at)
    .bind(w.crashes)
    .bind(w.run)
    .execute(conn)
    .await?;
    Ok(())
}

/// The session of an item as the runner reported it (every field the status allows; `at` is Matara's clock).
pub struct SessionWrite<'a> {
    pub status: SessionStatus,
    pub waiting_for: Option<&'a str>,
    pub until: Option<OffsetDateTime>,
    pub reason: Option<&'a str>,
    pub retry: Option<i32>,
    pub retries: Option<i32>,
    pub turn: Option<i32>,
    pub run: Option<i32>,
}

pub async fn set_session(
    conn: &mut PgConnection,
    id: Uuid,
    w: &SessionWrite<'_>,
    at: OffsetDateTime,
) -> Result<(), sqlx::Error> {
    sqlx::query(
        "UPDATE work_items SET session_status = $2, session_waiting_for = $3, session_until = $4, \
         session_reason = $5, session_retry = $6, session_retries = $7, session_turn = $8, session_run = $9, \
         session_since = $10 WHERE id = $1",
    )
    .bind(id)
    .bind(w.status.as_str())
    .bind(w.waiting_for)
    .bind(w.until)
    .bind(w.reason)
    .bind(w.retry)
    .bind(w.retries)
    .bind(w.turn)
    .bind(w.run)
    .bind(at)
    .execute(conn)
    .await?;
    Ok(())
}

pub async fn set_profile(
    conn: &mut PgConnection,
    id: Uuid,
    profile: Option<&str>,
    at: OffsetDateTime,
) -> Result<(), sqlx::Error> {
    sqlx::query("UPDATE work_items SET profile = $2, updated_at = $3 WHERE id = $1")
        .bind(id)
        .bind(profile)
        .bind(at)
        .execute(conn)
        .await?;
    Ok(())
}

pub async fn station_profiles(
    conn: &mut PgConnection,
    station: Uuid,
) -> Result<Vec<Profile>, sqlx::Error> {
    let p: Option<sqlx::types::Json<Vec<Profile>>> =
        sqlx::query_scalar("SELECT profiles FROM stations WHERE id = $1")
            .bind(station)
            .fetch_optional(conn)
            .await?;
    Ok(p.map(|j| j.0).unwrap_or_default())
}

pub async fn set_budget(
    conn: &mut PgConnection,
    id: Uuid,
    budget: i64,
    at: OffsetDateTime,
) -> Result<(), sqlx::Error> {
    sqlx::query("UPDATE work_items SET budget_nano = $2, updated_at = $3 WHERE id = $1")
        .bind(id)
        .bind(budget)
        .bind(at)
        .execute(conn)
        .await?;
    Ok(())
}

/// Work Order fields; `Some(None)` clears.
#[derive(Debug, Default, Clone, Copy)]
pub struct OrderFields {
    pub customer: Option<Option<Uuid>>,
    pub outcome: Option<Option<Uuid>>,
    pub due_on: Option<Option<Date>>,
}

pub async fn update_order_fields(
    conn: &mut PgConnection,
    id: Uuid,
    c: &OrderFields,
    at: OffsetDateTime,
) -> Result<(), sqlx::Error> {
    sqlx::query(
        "UPDATE work_items SET customer_user_id = CASE WHEN $2 THEN $3 ELSE customer_user_id END, \
            outcome_id = CASE WHEN $4 THEN $5 ELSE outcome_id END, due_on = CASE WHEN $6 THEN $7 ELSE due_on END, \
            updated_at = $8 WHERE id = $1",
    )
    .bind(id)
    .bind(c.customer.is_some())
    .bind(c.customer.flatten())
    .bind(c.outcome.is_some())
    .bind(c.outcome.flatten())
    .bind(c.due_on.is_some())
    .bind(c.due_on.flatten())
    .bind(at)
    .execute(conn)
    .await?;
    Ok(())
}

pub async fn user_exists(conn: &mut PgConnection, id: Uuid) -> Result<bool, sqlx::Error> {
    sqlx::query_scalar("SELECT EXISTS (SELECT 1 FROM users WHERE id = $1)")
        .bind(id)
        .fetch_one(conn)
        .await
}

pub async fn outcome_exists(conn: &mut PgConnection, id: Uuid) -> Result<bool, sqlx::Error> {
    sqlx::query_scalar("SELECT EXISTS (SELECT 1 FROM outcomes WHERE id = $1)")
        .bind(id)
        .fetch_one(conn)
        .await
}

// ---------------------------------------------------------------- Subtree, roll-up

#[derive(Debug, Clone, FromRow)]
pub struct SubtreeRow {
    pub id: Uuid,
    pub state: String,
    pub attempt: i32,
    pub supplying_station_id: Uuid,
}

/// The item `id` of Work Order `work_order_id` and everything below it: the item first, then by depth, age and id.
pub async fn subtree(
    conn: &mut PgConnection,
    work_order_id: Uuid,
    id: Uuid,
) -> Result<Vec<SubtreeRow>, sqlx::Error> {
    sqlx::query_as(
        "SELECT id, state, attempt, supplying_station_id FROM work_items \
         WHERE work_order_id = $1 AND $2 = ANY(path) ORDER BY depth, created_at, id",
    )
    .bind(work_order_id)
    .bind(id)
    .fetch_all(conn)
    .await
}

#[derive(Debug, Clone, FromRow)]
pub struct PathRow {
    pub id: Uuid,
    pub state: String,
    pub attempt: i32,
    pub spent_nano: i64,
    pub budget_nano: i64,
}

/// The rows of a `path` (root first).
pub async fn path_rows(
    conn: &mut PgConnection,
    path: &[Uuid],
) -> Result<Vec<PathRow>, sqlx::Error> {
    let mut rows: Vec<PathRow> = sqlx::query_as(
        "SELECT id, state, attempt, spent_nano, budget_nano FROM work_items WHERE id = ANY($1)",
    )
    .bind(path.to_vec())
    .fetch_all(conn)
    .await?;
    rows.sort_by_key(|r| path.iter().position(|p| *p == r.id));
    Ok(rows)
}

/// The largest `spent_nano` on a path: the first to overflow when spend is added.
pub async fn max_spent(conn: &mut PgConnection, path: &[Uuid]) -> Result<i64, sqlx::Error> {
    sqlx::query_scalar("SELECT COALESCE(max(spent_nano), 0) FROM work_items WHERE id = ANY($1)")
        .bind(path.to_vec())
        .fetch_one(conn)
        .await
}

/// Roll-up (§4.2): `spent_nano` of the item and every ancestor, `own_spend_nano` of the item.
pub async fn add_spend(
    conn: &mut PgConnection,
    item: Uuid,
    path: &[Uuid],
    amount: i64,
    at: OffsetDateTime,
) -> Result<(), sqlx::Error> {
    sqlx::query(
        "UPDATE work_items SET spent_nano = spent_nano + $3, \
            own_spend_nano = own_spend_nano + CASE WHEN id = $1 THEN $3 ELSE 0 END, updated_at = $4 \
         WHERE id = ANY($2)",
    )
    .bind(item)
    .bind(path.to_vec())
    .bind(amount)
    .bind(at)
    .execute(conn)
    .await?;
    Ok(())
}

// ---------------------------------------------------------------- Stations and names

#[derive(Debug, Clone, FromRow)]
pub struct StationInfo {
    pub id: Uuid,
    pub name: String,
    pub floor_revision_id: Uuid,
}

pub async fn station_info(
    conn: &mut PgConnection,
    id: Uuid,
) -> Result<Option<StationInfo>, sqlx::Error> {
    sqlx::query_as("SELECT id, name, floor_revision_id FROM stations WHERE id = $1")
        .bind(id)
        .fetch_optional(conn)
        .await
}

pub async fn user_name(conn: &mut PgConnection, id: Uuid) -> Result<Option<String>, sqlx::Error> {
    sqlx::query_scalar("SELECT name FROM users WHERE id = $1")
        .bind(id)
        .fetch_optional(conn)
        .await
}

pub async fn service_account_name(
    conn: &mut PgConnection,
    id: Uuid,
) -> Result<Option<String>, sqlx::Error> {
    sqlx::query_scalar("SELECT name FROM service_accounts WHERE id = $1")
        .bind(id)
        .fetch_optional(conn)
        .await
}

// ---------------------------------------------------------------- Rejections, Attachments, Spend Reports

#[allow(clippy::too_many_arguments)]
pub async fn insert_rejection(
    conn: &mut PgConnection,
    id: Uuid,
    item: Uuid,
    attempt: i32,
    reason: &str,
    actor: ActorRef,
    station: Option<Uuid>,
    at: OffsetDateTime,
) -> Result<(), sqlx::Error> {
    let (user, sa) = match actor {
        ActorRef::User(u) => (Some(u), None),
        ActorRef::ServiceAccount(s) => (None, Some(s)),
    };
    sqlx::query(
        "INSERT INTO rejections (id, work_item_id, attempt, reason, actor_kind, actor_user_id, \
            actor_service_account_id, actor_station_id, at, created_at, updated_at) \
         VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $9, $9)",
    )
    .bind(id)
    .bind(item)
    .bind(attempt)
    .bind(reason)
    .bind(actor.kind())
    .bind(user)
    .bind(sa)
    .bind(station)
    .bind(at)
    .execute(conn)
    .await?;
    Ok(())
}

pub struct NewAttachment<'a> {
    pub label: &'a str,
    pub url: Option<&'a str>,
    pub file: Option<(Uuid, &'a str)>,
}

pub async fn insert_attachments(
    conn: &mut PgConnection,
    item: Uuid,
    attached_on: &str,
    attempt: i32,
    items: &[NewAttachment<'_>],
    ids: &[Uuid],
    at: OffsetDateTime,
) -> Result<(), sqlx::Error> {
    if items.is_empty() {
        return Ok(());
    }
    let labels: Vec<&str> = items.iter().map(|a| a.label).collect();
    let urls: Vec<Option<&str>> = items.iter().map(|a| a.url).collect();
    let floors: Vec<Option<Uuid>> = items.iter().map(|a| a.file.map(|f| f.0)).collect();
    let shas: Vec<Option<&str>> = items.iter().map(|a| a.file.map(|f| f.1)).collect();
    let ordinals: Vec<i32> = (0..items.len() as i32).collect();
    sqlx::query(
        "INSERT INTO attachments (id, work_item_id, attached_on, attempt, label, url, file_floor_id, file_sha256, \
                ordinal, created_at, updated_at) \
         SELECT t.id, $1, $2, $3, t.label, t.url, t.floor_id, t.sha256, t.ordinal, $4, $4 \
         FROM unnest($5::uuid[], $6::text[], $7::text[], $8::int[], $9::uuid[], $10::text[]) \
           AS t(id, label, url, ordinal, floor_id, sha256)",
    )
    .bind(item)
    .bind(attached_on)
    .bind(attempt)
    .bind(at)
    .bind(ids.to_vec())
    .bind(labels)
    .bind(urls)
    .bind(ordinals)
    .bind(floors)
    .bind(shas)
    .execute(conn)
    .await?;
    Ok(())
}

/// What a Spend Report was spent on, as its runner reports it; each part may be missing.
#[derive(Debug, Clone, Default)]
pub struct SpendUsage {
    pub input_tokens: Option<i64>,
    pub output_tokens: Option<i64>,
    pub cache_read_tokens: Option<i64>,
    pub cache_write_tokens: Option<i64>,
    pub model: Option<String>,
}

pub async fn insert_spend_report(
    conn: &mut PgConnection,
    id: Uuid,
    item: Uuid,
    amount: i64,
    service_account: Uuid,
    usage: &SpendUsage,
    at: OffsetDateTime,
) -> Result<(), sqlx::Error> {
    sqlx::query(
        "INSERT INTO spend_reports (id, work_item_id, amount_nano, service_account_id, input_tokens, output_tokens, \
                cache_read_tokens, cache_write_tokens, model, at, created_at, updated_at) \
         VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $10, $10)",
    )
    .bind(id)
    .bind(item)
    .bind(amount)
    .bind(service_account)
    .bind(usage.input_tokens)
    .bind(usage.output_tokens)
    .bind(usage.cache_read_tokens)
    .bind(usage.cache_write_tokens)
    .bind(usage.model.as_deref())
    .bind(at)
    .execute(conn)
    .await?;
    Ok(())
}

// ---------------------------------------------------------------- transcripts

/// A kept part of a transcript.
#[derive(Debug, Clone, sqlx::FromRow)]
pub struct TranscriptRow {
    pub seq: i64,
    pub attempt: i32,
    pub turn: i32,
    pub size: i32,
    pub created_at: OffsetDateTime,
}

/// The bytes the item's transcript holds.
pub async fn transcript_size(conn: &mut PgConnection, item: Uuid) -> Result<i64, sqlx::Error> {
    sqlx::query_scalar(
        "SELECT COALESCE(SUM(size), 0)::bigint FROM transcript_parts WHERE work_item_id = $1",
    )
    .bind(item)
    .fetch_one(conn)
    .await
}

/// Keep a part. `place` is the file and the byte offset the part starts at in it: a part of the same place is
/// not kept twice, the one kept is returned (and `false`).
#[allow(clippy::too_many_arguments)]
pub async fn insert_transcript_part(
    conn: &mut PgConnection,
    item: Uuid,
    attempt: i32,
    turn: i32,
    body: &str,
    place: Option<(Uuid, i64)>,
    service_account: Uuid,
    at: OffsetDateTime,
) -> Result<(TranscriptRow, bool), sqlx::Error> {
    let size = i32::try_from(body.len()).unwrap_or(i32::MAX);
    let (file, from) = place.unzip();
    let inserted: Option<TranscriptRow> = sqlx::query_as(
        "INSERT INTO transcript_parts (work_item_id, attempt, turn, body, size, file_id, start_offset, \
                service_account_id, created_at) \
         VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9) \
         ON CONFLICT (work_item_id, file_id, start_offset) DO NOTHING \
         RETURNING seq, attempt, turn, size, created_at",
    )
    .bind(item)
    .bind(attempt)
    .bind(turn)
    .bind(body)
    .bind(size)
    .bind(file)
    .bind(from)
    .bind(service_account)
    .bind(at)
    .fetch_optional(&mut *conn)
    .await?;
    if let Some(row) = inserted {
        return Ok((row, true));
    }
    let row = sqlx::query_as(
        "SELECT seq, attempt, turn, size, created_at FROM transcript_parts \
         WHERE work_item_id = $1 AND file_id = $2 AND start_offset = $3",
    )
    .bind(item)
    .bind(file)
    .bind(from)
    .fetch_one(conn)
    .await?;
    Ok((row, false))
}

/// The item's transcript, part by part in the order they came (of one attempt or of every attempt, with a line
/// before the parts of each attempt then), read as the stream is read. The reader is not tied to a connection of
/// the caller.
pub fn transcript_stream(
    pool: sqlx::PgPool,
    item: Uuid,
    attempt: Option<i32>,
) -> impl futures_util::Stream<Item = Result<bytes::Bytes, std::io::Error>> {
    use futures_util::StreamExt;
    let (tx, rx) = tokio::sync::mpsc::channel::<Result<bytes::Bytes, std::io::Error>>(4);
    tokio::spawn(async move {
        let mut rows = sqlx::query_as::<_, (i32, String)>(
            "SELECT attempt, body FROM transcript_parts WHERE work_item_id = $1 \
             AND ($2::int IS NULL OR attempt = $2) ORDER BY attempt, seq",
        )
        .bind(item)
        .bind(attempt)
        .fetch(&pool);
        let mut current = None;
        while let Some(row) = rows.next().await {
            let out = match row {
                Ok((a, body)) => {
                    if attempt.is_none() && current != Some(a) {
                        current = Some(a);
                        let line = format!("{{\"kind\":\"attempt\",\"attempt\":{a}}}\n");
                        if tx.send(Ok(bytes::Bytes::from(line))).await.is_err() {
                            return;
                        }
                    }
                    Ok(bytes::Bytes::from(body))
                }
                Err(e) => Err(std::io::Error::other(e)),
            };
            let failed = out.is_err();
            if tx.send(out).await.is_err() || failed {
                return;
            }
        }
    });
    futures_util::stream::unfold(rx, |mut rx| async move { rx.recv().await.map(|v| (v, rx)) })
}

// ---------------------------------------------------------------- lists

/// A bound value of a dynamically assembled list query.
#[derive(Debug, Clone)]
enum Arg {
    Id(Uuid),
    Text(String),
    Ids(Vec<Uuid>),
}

/// Conditions with numbered placeholders, collected in order.
#[derive(Default)]
struct Where {
    conds: Vec<String>,
    args: Vec<Arg>,
}

impl Where {
    fn push(&mut self, template: &str, arg: Arg) {
        self.args.push(arg);
        self.conds
            .push(template.replace("$?", &format!("${}", self.args.len())));
    }

    fn visibility(&mut self, principal: &Principal, alias: &str) {
        let f = work_item_filter(principal, alias, self.args.len() + 1);
        self.args.extend(f.values.into_iter().map(Arg::Id));
        self.conds.push(f.sql);
    }

    fn sql(&self) -> String {
        if self.conds.is_empty() {
            "TRUE".to_owned()
        } else {
            self.conds.join(" AND ")
        }
    }
}

async fn run_list<T>(
    conn: &mut PgConnection,
    sql: String,
    args: Vec<Arg>,
    limit: i64,
) -> Result<Vec<T>, sqlx::Error>
where
    T: for<'r> FromRow<'r, sqlx::postgres::PgRow> + Send + Unpin,
{
    let mut q = sqlx::query_as::<_, T>(AssertSqlSafe(sql));
    for a in args {
        q = match a {
            Arg::Id(v) => q.bind(v),
            Arg::Text(v) => q.bind(v),
            Arg::Ids(v) => q.bind(v),
        };
    }
    q.bind(limit).fetch_all(conn).await
}

fn ts(t: OffsetDateTime) -> String {
    crate::domain::time::format(t)
}

fn cursor_ts_id(after: Option<Vec<Value>>) -> Result<Option<(String, Uuid)>, ApiError> {
    keyset::name_id(after)
}

#[derive(Debug, Default, Clone)]
pub struct ItemFilter {
    pub floor_id: Option<Uuid>,
    pub floor_revision_id: Option<Uuid>,
    pub outcome_id: Option<Uuid>,
    pub customer_id: Option<Uuid>,
    pub work_order_id: Option<Uuid>,
    pub parent_id: Option<Uuid>,
    pub supplying_station_id: Option<Uuid>,
    pub customer_station_id: Option<Uuid>,
    pub current_station_id: Option<Uuid>,
    pub verifies_id: Option<Uuid>,
    pub state: Option<String>,
}

impl ItemFilter {
    fn pairs(&self) -> Vec<(&'static str, String)> {
        let id = |v: &Option<Uuid>| v.map(|u| u.to_string());
        [
            ("floor_id", id(&self.floor_id)),
            ("floor_revision_id", id(&self.floor_revision_id)),
            ("outcome_id", id(&self.outcome_id)),
            ("customer_id", id(&self.customer_id)),
            ("work_order_id", id(&self.work_order_id)),
            ("parent_id", id(&self.parent_id)),
            ("supplying_station_id", id(&self.supplying_station_id)),
            ("customer_station_id", id(&self.customer_station_id)),
            ("current_station_id", id(&self.current_station_id)),
            ("verifies_id", id(&self.verifies_id)),
            ("state", self.state.clone()),
        ]
        .into_iter()
        .filter_map(|(k, v)| v.map(|v| (k, v)))
        .collect()
    }

    fn apply(&self, w: &mut Where) {
        let id = |w: &mut Where, t: &str, v: Option<Uuid>| {
            if let Some(v) = v {
                w.push(t, Arg::Id(v));
            }
        };
        id(w, "w.floor_id = $?", self.floor_id);
        id(w, "w.floor_revision_id = $?", self.floor_revision_id);
        id(w, "w.outcome_id = $?", self.outcome_id);
        id(w, "w.customer_user_id = $?", self.customer_id);
        id(w, "w.work_order_id = $?", self.work_order_id);
        id(w, "w.parent_id = $?", self.parent_id);
        id(w, "w.supplying_station_id = $?", self.supplying_station_id);
        id(w, "w.customer_station_id = $?", self.customer_station_id);
        id(
            w,
            "(CASE WHEN w.state IN ('in_handoff','in_work','paused') THEN w.supplying_station_id ELSE w.customer_station_id END) = $?",
            self.current_station_id,
        );
        id(
            w,
            "EXISTS (SELECT 1 FROM work_item_verifies vv WHERE vv.verifier_id = w.id AND vv.verified_id = $?)",
            self.verifies_id,
        );
        if let Some(s) = &self.state {
            w.push("w.state = $?", Arg::Text(s.clone()));
        }
    }
}

/// Work Orders, newest first: `created_at desc, id desc`. Roots are readable iff the root item is.
pub async fn list_work_orders(
    conn: &mut PgConnection,
    principal: &Principal,
    f: &ItemFilter,
    page: &Page,
) -> Result<Paged<ItemRow>, ApiError> {
    let pairs = f.pairs();
    let refs: Vec<(&str, &str)> = pairs.iter().map(|(k, v)| (*k, v.as_str())).collect();
    let filter = page::filter_hash("created_desc", &refs);
    let mut w = Where::default();
    w.conds.push("w.parent_id IS NULL".into());
    f.apply(&mut w);
    w.visibility(principal, "w");
    if let Some((at, id)) = cursor_ts_id(page::after(page, &filter)?)? {
        w.args.push(Arg::Text(at));
        let t = w.args.len();
        w.args.push(Arg::Id(id));
        w.conds.push(format!(
            "(w.created_at, w.id) < (${t}::timestamptz, ${})",
            t + 1
        ));
    }
    let sql = format!(
        "{ITEM_SELECT}WHERE {} ORDER BY w.created_at DESC, w.id DESC LIMIT ${}",
        w.sql(),
        w.args.len() + 1
    );
    let rows = run_list(conn, sql, w.args, page::fetch_size(page.limit)).await?;
    Ok(page::finish(rows, page.limit, &filter, |r: &ItemRow| {
        vec![json!(ts(r.created_at)), json!(r.id.to_string())]
    }))
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ItemOrder {
    Created,
    Tree,
}

/// Work Items: `created` is `created_at, id`; `tree` is `work_order_id`, then `path` (depth-first).
pub async fn list_work_items(
    conn: &mut PgConnection,
    principal: &Principal,
    f: &ItemFilter,
    order: ItemOrder,
    page: &Page,
) -> Result<Paged<ItemRow>, ApiError> {
    let pairs = f.pairs();
    let refs: Vec<(&str, &str)> = pairs.iter().map(|(k, v)| (*k, v.as_str())).collect();
    let name = if order == ItemOrder::Tree {
        "tree"
    } else {
        "created"
    };
    let filter = page::filter_hash(name, &refs);
    let mut w = Where::default();
    f.apply(&mut w);
    w.visibility(principal, "w");
    let after = page::after(page, &filter)?;
    let order_sql = match order {
        ItemOrder::Created => {
            if let Some((at, id)) = cursor_ts_id(after)? {
                w.args.push(Arg::Text(at));
                let t = w.args.len();
                w.args.push(Arg::Id(id));
                w.conds.push(format!(
                    "(w.created_at, w.id) > (${t}::timestamptz, ${})",
                    t + 1
                ));
            }
            "w.created_at, w.id"
        }
        ItemOrder::Tree => {
            match after.as_deref() {
                None => {}
                Some([wo, path]) => {
                    let wo = wo
                        .as_str()
                        .and_then(crate::domain::ids::parse_id)
                        .ok_or_else(ApiError::invalid_cursor)?;
                    let path: Vec<Uuid> = path
                        .as_array()
                        .ok_or_else(ApiError::invalid_cursor)?
                        .iter()
                        .map(|v| v.as_str().and_then(crate::domain::ids::parse_id))
                        .collect::<Option<_>>()
                        .ok_or_else(ApiError::invalid_cursor)?;
                    w.args.push(Arg::Id(wo));
                    let t = w.args.len();
                    w.args.push(Arg::Ids(path));
                    w.conds
                        .push(format!("(w.work_order_id, w.path) > (${t}, ${})", t + 1));
                }
                Some(_) => return Err(ApiError::invalid_cursor()),
            }
            "w.work_order_id, w.path"
        }
    };
    let sql = format!(
        "{ITEM_SELECT}WHERE {} ORDER BY {order_sql} LIMIT ${}",
        w.sql(),
        w.args.len() + 1
    );
    let rows = run_list(conn, sql, w.args, page::fetch_size(page.limit)).await?;
    Ok(page::finish(
        rows,
        page.limit,
        &filter,
        |r: &ItemRow| match order {
            ItemOrder::Created => vec![json!(ts(r.created_at)), json!(r.id.to_string())],
            ItemOrder::Tree => vec![
                json!(r.work_order_id.to_string()),
                json!(r.path.iter().map(Uuid::to_string).collect::<Vec<_>>()),
            ],
        },
    ))
}

/// One line of the runs list of a Floor (ADR-0024): a Work Item of the Floor, of any Revision, that should have a
/// runner or whose runner has not yet been reported stopped.
#[derive(Debug, Clone, FromRow)]
pub struct RunRow {
    pub id: Uuid,
    pub work_order_id: Uuid,
    pub floor_revision_id: Uuid,
    pub revision_number: i32,
    pub supplying_station_id: Uuid,
    pub station_name: String,
    pub station_profiles: sqlx::types::Json<Vec<Profile>>,
    pub profile: Option<String>,
    pub state: String,
    pub wanted: String,
    pub wanted_question_id: Option<Uuid>,
    pub wanted_since: OffsetDateTime,
    pub wanted_reason: Option<String>,
    pub held_detail: Option<String>,
    pub actual: Option<String>,
    pub actual_waiting_for: Option<String>,
    pub actual_reason: Option<String>,
    pub actual_since: Option<OffsetDateTime>,
    pub actual_crashes: i32,
    pub actual_run: i32,
    pub wanted_run: i32,
    pub created_at: OffsetDateTime,
}

/// The runs list of Floor `floor_id`, by `created_at, id`: every Work Item whose Work Order is of the Floor (children
/// carry no `floor_id`, so the Floor is the root's), whatever its Revision, unless `wanted` is `stopped` and `actual` is `stopped` or was never reported (no
/// infrastructure was ever reported for it, so there is nothing to remove).
pub async fn list_runs(
    conn: &mut PgConnection,
    principal: &Principal,
    floor_id: Uuid,
    page: &Page,
) -> Result<Paged<RunRow>, ApiError> {
    let floor = floor_id.to_string();
    let filter = page::filter_hash("runs", &[("floor_id", floor.as_str())]);
    let mut w = Where::default();
    // `o` is always a root; saying so lets the planner use the partial index `work_items_floor_root`
    w.push("o.floor_id = $? AND o.parent_id IS NULL", Arg::Id(floor_id));
    w.conds
        .push("NOT (w.wanted = 'stopped' AND (w.actual IS NULL OR w.actual = 'stopped'))".into());
    w.visibility(principal, "w");
    if let Some((at, id)) = cursor_ts_id(page::after(page, &filter)?)? {
        w.args.push(Arg::Text(at));
        let t = w.args.len();
        w.args.push(Arg::Id(id));
        w.conds.push(format!(
            "(w.created_at, w.id) > (${t}::timestamptz, ${})",
            t + 1
        ));
    }
    let sql = format!(
        "SELECT w.id, w.work_order_id, o.floor_revision_id, r.number AS revision_number, \
                w.supplying_station_id, s.name AS station_name, s.profiles AS station_profiles, w.profile, \
                w.state, w.wanted, w.wanted_question_id, w.wanted_since, w.wanted_reason, w.held_detail, \
                w.actual, w.actual_waiting_for, w.actual_reason, w.actual_since, w.actual_crashes, w.actual_run, \
                w.wanted_run, w.created_at \
         FROM work_items w \
         JOIN work_items o ON o.id = w.work_order_id \
         JOIN floor_revisions r ON r.id = o.floor_revision_id \
         JOIN stations s ON s.id = w.supplying_station_id \
         WHERE {} ORDER BY w.created_at, w.id LIMIT ${}",
        w.sql(),
        w.args.len() + 1
    );
    let rows = run_list(conn, sql, w.args, page::fetch_size(page.limit)).await?;
    Ok(page::finish(rows, page.limit, &filter, |r: &RunRow| {
        vec![json!(ts(r.created_at)), json!(r.id.to_string())]
    }))
}

#[derive(Debug, Clone, FromRow)]
pub struct RejectionRow {
    pub id: Uuid,
    pub work_item_id: Uuid,
    pub attempt: i32,
    pub reason: String,
    pub actor_kind: String,
    pub actor_user_id: Option<Uuid>,
    pub actor_service_account_id: Option<Uuid>,
    pub actor_station_id: Option<Uuid>,
    pub actor_name: String,
    pub at: OffsetDateTime,
    pub created_at: OffsetDateTime,
    pub updated_at: OffsetDateTime,
}

/// Rejections by `at, id`, of readable items.
pub async fn list_rejections(
    conn: &mut PgConnection,
    principal: &Principal,
    work_item_id: Option<Uuid>,
    page: &Page,
) -> Result<Paged<RejectionRow>, ApiError> {
    let id_s = work_item_id.map(|u| u.to_string());
    let pairs: Vec<(&str, &str)> = id_s.iter().map(|s| ("work_item_id", s.as_str())).collect();
    let filter = page::filter_hash("at_id", &pairs);
    let mut w = Where::default();
    if let Some(i) = work_item_id {
        w.push("r.work_item_id = $?", Arg::Id(i));
    }
    w.visibility(principal, "w");
    if let Some((at, id)) = cursor_ts_id(page::after(page, &filter)?)? {
        w.args.push(Arg::Text(at));
        let t = w.args.len();
        w.args.push(Arg::Id(id));
        w.conds
            .push(format!("(r.at, r.id) > (${t}::timestamptz, ${})", t + 1));
    }
    let sql = format!(
        "SELECT r.id, r.work_item_id, r.attempt, r.reason, r.actor_kind, r.actor_user_id, \
                r.actor_service_account_id, r.actor_station_id, \
                COALESCE(st.name, u.name, sa.name, '') AS actor_name, r.at, r.created_at, r.updated_at \
         FROM rejections r JOIN work_items w ON w.id = r.work_item_id \
         LEFT JOIN stations st ON st.id = r.actor_station_id \
         LEFT JOIN users u ON u.id = r.actor_user_id \
         LEFT JOIN service_accounts sa ON sa.id = r.actor_service_account_id \
         WHERE {} ORDER BY r.at, r.id LIMIT ${}",
        w.sql(),
        w.args.len() + 1
    );
    let rows = run_list(conn, sql, w.args, page::fetch_size(page.limit)).await?;
    Ok(page::finish(
        rows,
        page.limit,
        &filter,
        |r: &RejectionRow| vec![json!(ts(r.at)), json!(r.id.to_string())],
    ))
}

#[derive(Debug, Clone, FromRow)]
pub struct AttachmentRow {
    pub id: Uuid,
    pub work_item_id: Uuid,
    pub attached_on: String,
    pub attempt: i32,
    pub label: String,
    pub url: Option<String>,
    pub file_floor_id: Option<Uuid>,
    pub file_sha256: Option<String>,
    pub file_size: Option<i64>,
    pub file_media_type: Option<String>,
    pub ordinal: i32,
    pub created_at: OffsetDateTime,
    pub updated_at: OffsetDateTime,
}

/// Attachments by `created_at, ordinal, id`, of readable items.
pub async fn list_attachments(
    conn: &mut PgConnection,
    principal: &Principal,
    work_item_id: Option<Uuid>,
    page: &Page,
) -> Result<Paged<AttachmentRow>, ApiError> {
    let id_s = work_item_id.map(|u| u.to_string());
    let pairs: Vec<(&str, &str)> = id_s.iter().map(|s| ("work_item_id", s.as_str())).collect();
    let filter = page::filter_hash("created_ordinal_id", &pairs);
    let mut w = Where::default();
    if let Some(i) = work_item_id {
        w.push("a.work_item_id = $?", Arg::Id(i));
    }
    w.visibility(principal, "w");
    match page::after(page, &filter)?.as_deref() {
        None => {}
        Some([at, ord, id]) => {
            let ord = ord
                .as_i64()
                .and_then(|o| i32::try_from(o).ok())
                .ok_or_else(ApiError::invalid_cursor)?;
            let (at, id) = cursor_ts_id(Some(vec![at.clone(), id.clone()]))?
                .ok_or_else(ApiError::invalid_cursor)?;
            w.args.push(Arg::Text(at));
            let t = w.args.len();
            w.args.push(Arg::Text(ord.to_string()));
            w.args.push(Arg::Id(id));
            w.conds.push(format!(
                "(a.created_at, a.ordinal, a.id) > (${t}::timestamptz, ${}::int, ${})",
                t + 1,
                t + 2
            ));
        }
        Some(_) => return Err(ApiError::invalid_cursor()),
    }
    let sql = format!(
        "SELECT a.id, a.work_item_id, a.attached_on, a.attempt, a.label, a.url, a.file_floor_id, a.file_sha256, \
                f.size AS file_size, f.media_type AS file_media_type, a.ordinal, a.created_at, a.updated_at \
         FROM attachments a JOIN work_items w ON w.id = a.work_item_id \
         LEFT JOIN files f ON f.floor_id = a.file_floor_id AND f.sha256 = a.file_sha256 \
         WHERE {} ORDER BY a.created_at, a.ordinal, a.id LIMIT ${}",
        w.sql(),
        w.args.len() + 1
    );
    let rows = run_list(conn, sql, w.args, page::fetch_size(page.limit)).await?;
    Ok(page::finish(
        rows,
        page.limit,
        &filter,
        |r: &AttachmentRow| {
            vec![
                json!(ts(r.created_at)),
                json!(r.ordinal),
                json!(r.id.to_string()),
            ]
        },
    ))
}

#[derive(Debug, Clone, FromRow)]
pub struct SpendRow {
    pub id: Uuid,
    pub work_item_id: Uuid,
    pub amount_nano: i64,
    pub service_account_id: Uuid,
    pub station_id: Uuid,
    pub input_tokens: Option<i64>,
    pub output_tokens: Option<i64>,
    pub cache_read_tokens: Option<i64>,
    pub cache_write_tokens: Option<i64>,
    pub model: Option<String>,
    pub at: OffsetDateTime,
    pub created_at: OffsetDateTime,
    pub updated_at: OffsetDateTime,
}

const SPEND_SELECT: &str = "SELECT s.id, s.work_item_id, s.amount_nano, s.service_account_id, \
    w.supplying_station_id AS station_id, s.input_tokens, s.output_tokens, s.cache_read_tokens, \
    s.cache_write_tokens, s.model, s.at, s.created_at, s.updated_at \
    FROM spend_reports s JOIN work_items w ON w.id = s.work_item_id ";

pub async fn get_spend_report(
    conn: &mut PgConnection,
    id: Uuid,
) -> Result<Option<SpendRow>, sqlx::Error> {
    sqlx::query_as(AssertSqlSafe(format!("{SPEND_SELECT}WHERE s.id = $1")))
        .bind(id)
        .fetch_optional(conn)
        .await
}

/// Spend Reports by `at, id`, of readable items.
pub async fn list_spend_reports(
    conn: &mut PgConnection,
    principal: &Principal,
    work_item_id: Option<Uuid>,
    page: &Page,
) -> Result<Paged<SpendRow>, ApiError> {
    let id_s = work_item_id.map(|u| u.to_string());
    let pairs: Vec<(&str, &str)> = id_s.iter().map(|s| ("work_item_id", s.as_str())).collect();
    let filter = page::filter_hash("at_id", &pairs);
    let mut w = Where::default();
    if let Some(i) = work_item_id {
        w.push("s.work_item_id = $?", Arg::Id(i));
    }
    w.visibility(principal, "w");
    if let Some((at, id)) = cursor_ts_id(page::after(page, &filter)?)? {
        w.args.push(Arg::Text(at));
        let t = w.args.len();
        w.args.push(Arg::Id(id));
        w.conds
            .push(format!("(s.at, s.id) > (${t}::timestamptz, ${})", t + 1));
    }
    let sql = format!(
        "{SPEND_SELECT}WHERE {} ORDER BY s.at, s.id LIMIT ${}",
        w.sql(),
        w.args.len() + 1
    );
    let rows = run_list(conn, sql, w.args, page::fetch_size(page.limit)).await?;
    Ok(page::finish(rows, page.limit, &filter, |r: &SpendRow| {
        vec![json!(ts(r.at)), json!(r.id.to_string())]
    }))
}
