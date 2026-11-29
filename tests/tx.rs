//! ADR-0003: one transaction per action, retried on 40P01 and 40001, locks in a fixed order.

mod support;

use futures_util::future::BoxFuture;
use matara::{
    app::tx::{self, Locks, MAX_RETRIES},
    http::problem::ApiError,
};
use sqlx::PgConnection;
use std::{
    sync::{
        Arc,
        atomic::{AtomicU32, Ordering},
    },
    time::Duration,
};
use support::{fixtures::floor_with_station, pg::TestDb};
use uuid::Uuid;

fn work<T, F>(f: F) -> F
where
    F: for<'c> Fn(&'c mut PgConnection) -> BoxFuture<'c, Result<T, ApiError>>
        + Send
        + Sync
        + 'static,
{
    f
}

async fn insert_floor_row(c: &mut PgConnection, name: &str) -> Result<(), sqlx::Error> {
    // outcomes is the simplest table to write to
    sqlx::query("INSERT INTO outcomes (id, name, created_by_kind, created_by_id, created_at, updated_at) VALUES ($1, $2, 'user', $1, now(), now())")
        .bind(Uuid::now_v7())
        .bind(name)
        .execute(c)
        .await?;
    Ok(())
}

async fn count(db: &TestDb, name: &str) -> i64 {
    sqlx::query_scalar("SELECT count(*) FROM outcomes WHERE name = $1")
        .bind(name)
        .fetch_one(&db.pool)
        .await
        .unwrap()
}

#[tokio::test]
async fn commits_on_ok_and_rolls_back_on_error() {
    let db = TestDb::new().await;
    let v = tx::run(
        &db.pool,
        work(|c| {
            Box::pin(async move {
                insert_floor_row(c, "kept").await?;
                Ok(7)
            })
        }),
    )
    .await
    .unwrap();
    assert_eq!(v, 7);
    let e = tx::run(
        &db.pool,
        work(|c| {
            Box::pin(async move {
                insert_floor_row(c, "dropped").await?;
                Err::<(), _>(ApiError::conflict("no"))
            })
        }),
    )
    .await
    .unwrap_err();
    assert_eq!(e.status, 409);
    assert_eq!(
        (count(&db, "kept").await, count(&db, "dropped").await),
        (1, 0)
    );
}

#[tokio::test]
async fn a_deadlock_is_retried_whole_and_both_sides_finish() {
    let db = TestDb::new().await;
    let mut conn = db.pool.acquire().await.unwrap();
    for n in ["a", "b"] {
        insert_floor_row(&mut conn, n).await.unwrap();
    }
    drop(conn);
    let attempts = Arc::new(AtomicU32::new(0));
    let run_side = |first: &'static str, second: &'static str| {
        let (pool, attempts) = (db.pool.clone(), attempts.clone());
        tokio::spawn(async move {
            tx::run(
                &pool,
                work(move |c| {
                    let attempts = attempts.clone();
                    Box::pin(async move {
                        attempts.fetch_add(1, Ordering::SeqCst);
                        sqlx::query("SELECT 1 FROM outcomes WHERE name = $1 FOR UPDATE")
                            .bind(first)
                            .fetch_all(&mut *c)
                            .await?;
                        tokio::time::sleep(Duration::from_millis(300)).await;
                        sqlx::query("SELECT 1 FROM outcomes WHERE name = $1 FOR UPDATE")
                            .bind(second)
                            .fetch_all(&mut *c)
                            .await?;
                        Ok(())
                    })
                }),
            )
            .await
        })
    };
    let (x, y) = (run_side("a", "b"), run_side("b", "a"));
    x.await.unwrap().unwrap();
    y.await.unwrap().unwrap();
    assert!(
        attempts.load(Ordering::SeqCst) >= 3,
        "one side had to run again: {}",
        attempts.load(Ordering::SeqCst)
    );
}

#[tokio::test]
async fn a_serialization_failure_is_retried_and_a_persistent_one_gives_up_after_3_retries() {
    let db = TestDb::new().await;
    let attempts = Arc::new(AtomicU32::new(0));
    let a = attempts.clone();
    let r = tx::run(
        &db.pool,
        work(move |c| {
            let a = a.clone();
            Box::pin(async move {
                let n = a.fetch_add(1, Ordering::SeqCst);
                if n < 2 {
                    // raise SQLSTATE 40001 from the server
                    sqlx::query("DO $$ BEGIN RAISE EXCEPTION 'x' USING ERRCODE = '40001'; END $$")
                        .execute(c)
                        .await?;
                }
                Ok(n)
            })
        }),
    )
    .await
    .unwrap();
    assert_eq!((r, attempts.load(Ordering::SeqCst)), (2, 3));

    attempts.store(0, Ordering::SeqCst);
    let a = attempts.clone();
    let e = tx::run(
        &db.pool,
        work(move |c| {
            let a = a.clone();
            Box::pin(async move {
                a.fetch_add(1, Ordering::SeqCst);
                sqlx::query("DO $$ BEGIN RAISE EXCEPTION 'x' USING ERRCODE = '40P01'; END $$")
                    .execute(c)
                    .await?;
                Ok(())
            })
        }),
    )
    .await
    .unwrap_err();
    assert_eq!(e.status, 500);
    assert_eq!(attempts.load(Ordering::SeqCst), 1 + MAX_RETRIES);
}

#[tokio::test]
async fn other_errors_are_not_retried() {
    let db = TestDb::new().await;
    let attempts = Arc::new(AtomicU32::new(0));
    let a = attempts.clone();
    let e = tx::run(
        &db.pool,
        work(move |c| {
            let a = a.clone();
            Box::pin(async move {
                a.fetch_add(1, Ordering::SeqCst);
                sqlx::query("SELECT * FROM no_such_table")
                    .execute(c)
                    .await?;
                Ok(())
            })
        }),
    )
    .await
    .unwrap_err();
    assert_eq!(e.status, 500);
    assert_eq!(attempts.load(Ordering::SeqCst), 1);
}

#[tokio::test]
async fn adr_0003_locks_are_taken_in_order_and_hold_until_commit() {
    let db = TestDb::new().await;
    let (floor, rev, _, station) = floor_with_station(&db).await;
    let mut conn = db.pool.begin().await.unwrap();
    let mut locks = Locks::new();
    assert_eq!(locks.floors(&mut conn, &[floor, floor]).await.unwrap(), 1);
    assert_eq!(locks.floor_revisions(&mut conn, &[rev]).await.unwrap(), 1);
    assert_eq!(
        locks
            .stations(&mut conn, &[station, Uuid::now_v7()])
            .await
            .unwrap(),
        1,
        "unknown ids simply match no row"
    );
    assert_eq!(locks.work_orders(&mut conn, &[]).await.unwrap(), 0);
    assert_eq!(locks.history_seq(&mut conn).await.unwrap(), 0);
    // going back is a bug
    assert_eq!(
        locks
            .stations(&mut conn, &[station])
            .await
            .unwrap_err()
            .status,
        500
    );

    // the rows are really locked: another connection cannot take them
    let mut other = db.pool.acquire().await.unwrap();
    for sql in [
        "SELECT id FROM floors FOR UPDATE NOWAIT",
        "SELECT id FROM stations FOR UPDATE NOWAIT",
        "SELECT last FROM history_seq FOR UPDATE NOWAIT",
    ] {
        let e = sqlx::query(sql).fetch_all(&mut *other).await.unwrap_err();
        assert_eq!(
            e.as_database_error().and_then(|d| d.code()).as_deref(),
            Some("55P03"),
            "{sql}"
        );
    }
    conn.commit().await.unwrap();
    sqlx::query("SELECT id FROM stations FOR UPDATE NOWAIT")
        .fetch_all(&mut *other)
        .await
        .unwrap();
}

#[tokio::test]
async fn adr_0003_ascending_ids_within_a_stage_prevent_deadlocks() {
    let db = TestDb::new().await;
    let (_, _, group, s1) = floor_with_station(&db).await;
    // more Stations in the same group
    let rev: Uuid =
        sqlx::query_scalar("SELECT floor_revision_id FROM station_groups WHERE id = $1")
            .bind(group)
            .fetch_one(&db.pool)
            .await
            .unwrap();
    let mut ids = vec![s1];
    for n in 0..5 {
        let id = Uuid::now_v7();
        sqlx::query("INSERT INTO stations (id, group_id, floor_revision_id, name, created_at, updated_at) VALUES ($1, $2, $3, $4, now(), now())")
            .bind(id).bind(group).bind(rev).bind(format!("s{n}")).execute(&db.pool).await.unwrap();
        ids.push(id);
    }
    let attempts = Arc::new(AtomicU32::new(0));
    let mut tasks = Vec::new();
    for i in 0..12usize {
        let (pool, attempts) = (db.pool.clone(), attempts.clone());
        let mut mine = ids.clone();
        mine.rotate_left(i % ids.len());
        if i % 2 == 0 {
            mine.reverse();
        }
        tasks.push(tokio::spawn(async move {
            tx::run(
                &pool,
                work(move |c| {
                    let (attempts, mine) = (attempts.clone(), mine.clone());
                    Box::pin(async move {
                        attempts.fetch_add(1, Ordering::SeqCst);
                        let mut locks = Locks::new();
                        locks.stations(c, &mine).await?;
                        tokio::time::sleep(Duration::from_millis(20)).await;
                        Ok(())
                    })
                }),
            )
            .await
        }));
    }
    for t in tasks {
        t.await.unwrap().unwrap();
    }
    assert_eq!(
        attempts.load(Ordering::SeqCst),
        12,
        "no deadlock, so no retry"
    );
}
