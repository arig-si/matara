//! One transaction per action (ADR-0003): READ COMMITTED, retried whole on deadlock (40P01) or serialization
//! failure (40001), at most 3 retries; and the fixed row-lock order.

use crate::http::problem::ApiError;
use futures_util::future::BoxFuture;
use sqlx::{PgConnection, PgPool};
use std::time::Duration;
use uuid::Uuid;

pub const MAX_RETRIES: u32 = 3;

/// Run `f` in a transaction and commit; on a retryable failure, roll back and run it again.
/// `f` may run more than once, so it must not have side effects outside the transaction.
///
/// ```ignore
/// let id = tx::run(&pool, move |conn| {
///     let name = name.clone(); // clone what the future needs
///     Box::pin(async move {
///         insert(conn, &name).await?; // `?` turns sqlx errors into ApiError
///         Ok(new_id)
///     })
/// })
/// .await?;
/// ```
///
/// Write `f` as `move |conn| Box::pin(async move { … })` and clone what the future needs into it first: the
/// closure is `'static` (it is called with a connection of any lifetime), which is what keeps the futures `Send`.
pub async fn run<T, F>(pool: &PgPool, f: F) -> Result<T, ApiError>
where
    F: for<'c> Fn(&'c mut PgConnection) -> BoxFuture<'c, Result<T, ApiError>>
        + Send
        + Sync
        + 'static,
    T: Send,
{
    let mut attempt = 0;
    loop {
        match once(pool, &f).await {
            Err(e) if e.retryable && attempt < MAX_RETRIES => {
                attempt += 1;
                tracing::warn!(
                    attempt,
                    "transaction retried after deadlock or serialization failure"
                );
                // jitter, so two transactions that deadlocked do not retry in step
                let jitter = (Uuid::now_v7().as_u128() % 6) as u64;
                tokio::time::sleep(Duration::from_millis(5 * u64::from(attempt) + jitter)).await;
            }
            other => return other,
        }
    }
}

async fn once<T, F>(pool: &PgPool, f: &F) -> Result<T, ApiError>
where
    F: for<'c> Fn(&'c mut PgConnection) -> BoxFuture<'c, Result<T, ApiError>>,
{
    let mut tx = pool.begin().await?;
    match f(&mut tx).await {
        Ok(v) => {
            tx.commit().await?;
            Ok(v)
        }
        Err(e) => {
            // The error is the one to report; a failed rollback leaves a connection the pool discards.
            let _ = tx.rollback().await;
            Err(e)
        }
    }
}

/// The lock order of ADR-0003. A transaction takes its locks in ascending stage, and within a stage in ascending
/// id; `Locks` refuses (as an internal error) to go back to an earlier stage, which would risk a deadlock.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub enum Stage {
    /// The Floor row (Floor building, fork, submit, Default change) …
    Floor = 0,
    /// … then Floor Revision rows.
    FloorRevisions = 1,
    /// Station rows whose Load may change.
    Stations = 2,
    /// Work Order root rows (`work_items` where `id = work_order_id`): the mutex of a whole tree.
    WorkOrders = 3,
    /// The `history_seq` counter row, always last (ADR-0010).
    HistorySeq = 4,
}

#[derive(Debug, Default)]
pub struct Locks {
    stage: Option<Stage>,
    /// The highest id locked so far in the current stage.
    last_id: Option<Uuid>,
}

impl Locks {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn stage(&self) -> Option<Stage> {
        self.stage
    }

    /// Enter `next` for the (sorted, deduplicated) `ids`: never an earlier stage, and within a stage never an id
    /// below one already locked.
    fn enter(&mut self, next: Stage, ids: &[Uuid]) -> Result<(), ApiError> {
        let went_back = self.stage.is_some_and(|s| s > next);
        let same_stage = self.stage == Some(next);
        let below =
            same_stage && matches!((self.last_id, ids.first()), (Some(l), Some(f)) if *f < l);
        if went_back || below {
            tracing::error!(held = ?self.stage, wanted = ?next, "lock order violated");
            return Err(ApiError::internal());
        }
        if !same_stage {
            self.last_id = None;
        }
        self.stage = Some(next);
        self.last_id = ids.last().copied().or(self.last_id);
        Ok(())
    }

    /// Lock Floor rows, ascending id. Returns how many rows exist.
    pub async fn floors(
        &mut self,
        conn: &mut PgConnection,
        ids: &[Uuid],
    ) -> Result<usize, ApiError> {
        let ids = sorted(ids);
        self.enter(Stage::Floor, &ids)?;
        lock(
            conn,
            "SELECT id FROM floors WHERE id = ANY($1) ORDER BY id FOR UPDATE",
            &ids,
        )
        .await
    }

    pub async fn floor_revisions(
        &mut self,
        conn: &mut PgConnection,
        ids: &[Uuid],
    ) -> Result<usize, ApiError> {
        let ids = sorted(ids);
        self.enter(Stage::FloorRevisions, &ids)?;
        lock(
            conn,
            "SELECT id FROM floor_revisions WHERE id = ANY($1) ORDER BY id FOR UPDATE",
            &ids,
        )
        .await
    }

    /// Lock Station rows. `FOR NO KEY UPDATE`: a mutex among the transactions that take it, which does not block
    /// the foreign-key check (`FOR KEY SHARE`) of a Work Item inserted for another Station of the same tree. With
    /// `FOR UPDATE` that insert, holding its Work Order's lock, waits for a Station whose holder waits for that
    /// Work Order: a deadlock.
    pub async fn stations(
        &mut self,
        conn: &mut PgConnection,
        ids: &[Uuid],
    ) -> Result<usize, ApiError> {
        let ids = sorted(ids);
        self.enter(Stage::Stations, &ids)?;
        lock(
            conn,
            "SELECT id FROM stations WHERE id = ANY($1) ORDER BY id FOR NO KEY UPDATE",
            &ids,
        )
        .await
    }

    /// Lock the root rows of the given Work Orders (pass Work Order ids, not Work Item ids).
    pub async fn work_orders(
        &mut self,
        conn: &mut PgConnection,
        ids: &[Uuid],
    ) -> Result<usize, ApiError> {
        let ids = sorted(ids);
        self.enter(Stage::WorkOrders, &ids)?;
        lock(
            conn,
            "SELECT id FROM work_items WHERE id = ANY($1) AND id = work_order_id ORDER BY id FOR UPDATE",
            &ids,
        )
        .await
    }

    /// Lock the History counter row; call it last.
    pub async fn history_seq(&mut self, conn: &mut PgConnection) -> Result<i64, ApiError> {
        self.enter(Stage::HistorySeq, &[])?;
        let last: i64 = sqlx::query_scalar("SELECT last FROM history_seq WHERE id = 1 FOR UPDATE")
            .fetch_one(conn)
            .await?;
        Ok(last)
    }
}

fn sorted(ids: &[Uuid]) -> Vec<Uuid> {
    let mut ids = ids.to_vec();
    ids.sort_unstable();
    ids.dedup();
    ids
}

async fn lock(conn: &mut PgConnection, sql: &'static str, ids: &[Uuid]) -> Result<usize, ApiError> {
    let rows = sqlx::query_scalar::<_, Uuid>(sql)
        .bind(ids)
        .fetch_all(conn)
        .await?;
    Ok(rows.len())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn stages_are_ordered_as_in_adr_0003() {
        use Stage::*;
        assert!(
            Floor < FloorRevisions
                && FloorRevisions < Stations
                && Stations < WorkOrders
                && WorkOrders < HistorySeq
        );
    }

    #[test]
    fn going_back_a_stage_is_refused_but_staying_is_fine() {
        let mut l = Locks::new();
        assert!(l.enter(Stage::Stations, &[]).is_ok());
        assert!(l.enter(Stage::Stations, &[]).is_ok());
        assert!(l.enter(Stage::HistorySeq, &[]).is_ok());
        assert_eq!(l.enter(Stage::WorkOrders, &[]).unwrap_err().status, 500);
        assert_eq!(l.stage(), Some(Stage::HistorySeq));
    }

    #[test]
    fn within_a_stage_ids_must_ascend_across_calls() {
        let (a, b) = (Uuid::from_u128(1), Uuid::from_u128(2));
        let mut l = Locks::new();
        assert!(l.enter(Stage::Stations, &[b]).is_ok());
        assert!(
            l.enter(Stage::Stations, &[b]).is_ok(),
            "the same row again is harmless"
        );
        assert_eq!(l.enter(Stage::Stations, &[a]).unwrap_err().status, 500);
        // a new stage starts a new sequence
        assert!(l.enter(Stage::WorkOrders, &[a]).is_ok());
    }
}
