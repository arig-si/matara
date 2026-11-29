//! What Matara hears of Floors' floor-services and of their runners, and what it finds of their silence
//! (ADR-0026). Heard times live in `floor_links` and `runners_heard`, never in a row a Floor or Work Order lock
//! holds, so a heartbeat never waits behind a transaction.

use crate::domain::{ids::Uuid, responding};
use sqlx::{FromRow, PgConnection};
use time::OffsetDateTime;

/// One heartbeat of a Floor's floor-services at Matara's clock `at`, in one statement: the link heard now (up since
/// now when it was silent before: never heard, found down, or not heard for the link's silence), and each listed
/// runner heard, with the run it named. A listed item that is not of the Floor, is finished, or names a run older
/// than its `actual.run` is left out. The items taken.
pub async fn beat(
    conn: &mut PgConnection,
    t: responding::Times,
    floor: Uuid,
    at: OffsetDateTime,
    items: &[Uuid],
    runs: &[Option<i32>],
) -> Result<Vec<Uuid>, sqlx::Error> {
    sqlx::query_scalar(
        "WITH link AS ( \
           INSERT INTO floor_links AS l (floor_id, heard_at, up_since, down_since) VALUES ($1, $2, $2, NULL) \
           ON CONFLICT (floor_id) DO UPDATE SET \
             up_since = CASE WHEN l.heard_at IS NULL OR l.down_since IS NOT NULL OR l.heard_at < $3 \
                        THEN $2 ELSE l.up_since END, \
             heard_at = $2, down_since = NULL \
           RETURNING floor_id), \
         listed AS ( \
           SELECT DISTINCT ON (b.id) b.id, b.run FROM unnest($4::uuid[], $5::int4[]) AS b(id, run) \
           ORDER BY b.id, b.run DESC NULLS LAST), \
         taken AS ( \
           SELECT b.id, b.run FROM listed b \
           JOIN work_items w ON w.id = b.id JOIN work_items o ON o.id = w.work_order_id \
           WHERE o.floor_id = (SELECT floor_id FROM link) AND w.state NOT IN ('accepted', 'cancelled') \
             AND (b.run IS NULL OR b.run >= w.actual_run)) \
         INSERT INTO runners_heard AS h (work_item_id, at, run) SELECT id, $2, run FROM taken \
         ON CONFLICT (work_item_id) DO UPDATE SET at = EXCLUDED.at, run = EXCLUDED.run \
         RETURNING h.work_item_id",
    )
    .bind(floor)
    .bind(at)
    .bind(at - t.link_silent_after())
    .bind(items)
    .bind(runs)
    .fetch_all(conn)
    .await
}

/// Records, on every Floor whose floor-services Matara has not heard for the link's silence (or never), that its
/// link is down since `now`. The Floors newly found down.
pub async fn mark_links_down(
    conn: &mut PgConnection,
    t: responding::Times,
    now: OffsetDateTime,
) -> Result<Vec<Uuid>, sqlx::Error> {
    sqlx::query_scalar(
        "INSERT INTO floor_links AS l (floor_id, down_since) \
         SELECT f.id, $1 FROM floors f \
         ON CONFLICT (floor_id) DO UPDATE SET down_since = $1 \
           WHERE l.down_since IS NULL AND (l.heard_at IS NULL OR l.heard_at < $2) \
         RETURNING l.floor_id",
    )
    .bind(now)
    .bind(now - t.link_silent_after())
    .fetch_all(conn)
    .await
}

/// What the rule reads of an item that may be judged.
#[derive(Debug, Clone, FromRow)]
pub struct Candidate {
    pub id: Uuid,
    pub work_order_id: Uuid,
    pub wanted: String,
    pub held_kind: Option<String>,
    pub actual: Option<String>,
    pub actual_since: Option<OffsetDateTime>,
    pub actual_run: i32,
    pub wanted_run: i32,
    pub heard_at: Option<OffsetDateTime>,
    pub link_heard_at: Option<OffsetDateTime>,
    pub link_up_since: Option<OffsetDateTime>,
}

impl Candidate {
    pub fn facts(&self) -> responding::Facts<'_> {
        responding::Facts {
            wanted: &self.wanted,
            held: self.held_kind.is_some(),
            actual: self.actual.as_deref(),
            actual_since: self.actual_since,
            actual_run: self.actual_run,
            wanted_run: self.wanted_run,
            heard_at: self.heard_at,
            link_heard_at: self.link_heard_at,
            link_up_since: self.link_up_since,
        }
    }
}

const CANDIDATE: &str = "SELECT w.id, w.work_order_id, w.wanted, w.held_kind, w.actual, w.actual_since, \
    w.actual_run, w.wanted_run, h.at AS heard_at, l.heard_at AS link_heard_at, l.up_since AS link_up_since \
    FROM work_items w JOIN work_items o ON o.id = w.work_order_id \
    LEFT JOIN runners_heard h ON h.work_item_id = w.id LEFT JOIN floor_links l ON l.floor_id = o.floor_id ";

/// Every item the rule could judge: wanted and reported running (the partial index `work_items_responding`), no
/// new run asked for yet.
pub async fn candidates(conn: &mut PgConnection) -> Result<Vec<Candidate>, sqlx::Error> {
    sqlx::query_as(sqlx::AssertSqlSafe(format!(
        "{CANDIDATE}WHERE w.wanted = 'running' AND w.actual = 'running' AND w.wanted_run <= w.actual_run"
    )))
    .fetch_all(conn)
    .await
}

/// One item read again, for the rule under the Work Order lock.
pub async fn candidate(
    conn: &mut PgConnection,
    id: Uuid,
) -> Result<Option<Candidate>, sqlx::Error> {
    sqlx::query_as(sqlx::AssertSqlSafe(format!("{CANDIDATE}WHERE w.id = $1")))
        .bind(id)
        .fetch_optional(conn)
        .await
}

/// Matara found the item's runner not responding: the finding (now, the silent run, when it was last heard, the
/// silence it was judged by), a new run asked for (`wanted_run` one above `actual.run`), and one more silence in a
/// row.
pub async fn ask_new_run(
    conn: &mut PgConnection,
    t: responding::Times,
    id: Uuid,
    at: OffsetDateTime,
) -> Result<(), sqlx::Error> {
    sqlx::query(
        "UPDATE work_items w SET not_responding_at = $2, not_responding_run = w.actual_run, \
           not_responding_heard_at = (SELECT h.at FROM runners_heard h WHERE h.work_item_id = w.id), \
           not_responding_after = $3, wanted_run = w.actual_run + 1, silences = w.silences + 1 \
         WHERE w.id = $1",
    )
    .bind(id)
    .bind(at)
    .bind(i32::try_from(t.silent_after.whole_seconds()).unwrap_or(i32::MAX))
    .execute(conn)
    .await?;
    Ok(())
}

/// Clears each finding once a runner of a newer run than the silent one has been heard since (its own run, or the
/// item's `actual.run` when it named none).
pub async fn clear_findings(conn: &mut PgConnection) -> Result<u64, sqlx::Error> {
    let r = sqlx::query(
        "UPDATE work_items w SET not_responding_at = NULL, not_responding_run = NULL, \
           not_responding_heard_at = NULL \
         FROM runners_heard h \
         WHERE h.work_item_id = w.id AND w.not_responding_run IS NOT NULL AND h.at > w.not_responding_at \
           AND COALESCE(h.run, w.actual_run) > w.not_responding_run",
    )
    .execute(conn)
    .await?;
    Ok(r.rows_affected())
}

/// Sets the silences in a row back to 0 for every item whose run has been reported running for the time silences
/// are forgotten after and is heard now: had it been silent meanwhile, a new run would have been asked for.
pub async fn forget_silences(
    conn: &mut PgConnection,
    t: responding::Times,
    now: OffsetDateTime,
) -> Result<u64, sqlx::Error> {
    let r = sqlx::query(
        "UPDATE work_items w SET silences = 0 FROM runners_heard h \
         WHERE h.work_item_id = w.id AND w.silences > 0 AND w.held_kind IS NULL AND w.actual = 'running' \
           AND w.wanted_run <= w.actual_run AND w.actual_since <= $1 AND h.at >= $2",
    )
    .bind(now - t.silences_forgotten())
    .bind(now - t.silent_after)
    .execute(conn)
    .await?;
    Ok(r.rows_affected())
}
