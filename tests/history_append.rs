//! ADR-0010: `store::history::append` numbers events gap-free from a counter locked last, also under concurrent
//! writers and rollbacks, and notifies in the transaction.

mod support;

use matara::{
    app::tx::{self, Locks},
    http::problem::ApiError,
    store::history::{self, EventActor, NewEvent},
};
use sqlx::PgPool;
use support::{
    fixtures::{floor_with_station, insert_user},
    pg::TestDb,
};
use time::OffsetDateTime;
use uuid::Uuid;

async fn work_order(db: &TestDb) -> (Uuid, Uuid, Uuid) {
    let (floor, rev, _g, station) = floor_with_station(db).await;
    let user = insert_user(db, "member").await.unwrap();
    let id = Uuid::now_v7();
    sqlx::query(
        "INSERT INTO work_items (id, work_order_id, depth, path, title, request, supplying_station_id, budget_nano, \
         state, state_changed_at, floor_id, floor_revision_id, submitted_by_user_id, created_at, updated_at, wanted, wanted_since) \
         VALUES ($1, $1, 0, ARRAY[$1], 't', 'r', $2, 100, 'in_work', now(), $3, $4, $5, now(), now(), 'running', now())",
    )
    .bind(id)
    .bind(station)
    .bind(floor)
    .bind(rev)
    .bind(user)
    .execute(&db.pool)
    .await
    .unwrap();
    (id, user, station)
}

fn event(wo: Uuid, user: Uuid, kind: &'static str) -> NewEvent {
    NewEvent {
        at: OffsetDateTime::now_utc(),
        kind,
        actor: EventActor::User {
            id: user,
            name: "n".into(),
        },
        work_order_id: wo,
        work_item_id: wo,
        target_station_id: None,
        target_floor_revision_id: None,
        from_state: None,
        to_state: Some("in_work"),
        attempt: 1,
        detail: serde_json::json!({}),
    }
}

async fn seqs(pool: &PgPool) -> Vec<i64> {
    sqlx::query_scalar("SELECT seq FROM history_events ORDER BY seq")
        .fetch_all(pool)
        .await
        .unwrap()
}

#[tokio::test]
async fn events_get_consecutive_seqs_in_call_order() {
    let db = TestDb::new().await;
    let (wo, user, _) = work_order(&db).await;
    let out = tx::run(&db.pool, move |c| {
        Box::pin(async move {
            let mut locks = Locks::new();
            history::append(
                c,
                &mut locks,
                &[
                    event(wo, user, "submitted"),
                    event(wo, user, "started"),
                    event(wo, user, "paused"),
                ],
            )
            .await
        })
    })
    .await
    .unwrap();
    assert_eq!(out, vec![1, 2, 3]);
    let kinds: Vec<String> = sqlx::query_scalar("SELECT kind FROM history_events ORDER BY seq")
        .fetch_all(&db.pool)
        .await
        .unwrap();
    assert_eq!(kinds, ["submitted", "started", "paused"]);
}

#[tokio::test]
async fn seq_has_no_gaps_under_concurrent_writers_and_rollbacks() {
    let db = TestDb::new().await;
    let (wo, user, _) = work_order(&db).await;
    let mut tasks = Vec::new();
    for w in 0..12u32 {
        let pool = db.pool.clone();
        tasks.push(tokio::spawn(async move {
            for i in 0..10u32 {
                let fail = (w + i) % 5 == 0;
                let r: Result<(), ApiError> = tx::run(&pool, move |c| {
                    Box::pin(async move {
                        let mut locks = Locks::new();
                        let n = 1 + (i % 3) as usize;
                        let evs: Vec<NewEvent> =
                            (0..n).map(|_| event(wo, user, "accepted")).collect();
                        history::append(c, &mut locks, &evs).await?;
                        if fail {
                            return Err(ApiError::conflict("rolled back on purpose"));
                        }
                        Ok(())
                    })
                })
                .await;
                assert_eq!(r.is_err(), fail);
            }
        }));
    }
    for t in tasks {
        t.await.unwrap();
    }
    let s = seqs(&db.pool).await;
    assert!(!s.is_empty());
    let want: Vec<i64> = (1..=s.len() as i64).collect();
    assert_eq!(s, want, "seq must be 1..=N without gaps");
    let last: i64 = sqlx::query_scalar("SELECT last FROM history_seq")
        .fetch_one(&db.pool)
        .await
        .unwrap();
    assert_eq!(last, s.len() as i64);
}

#[tokio::test]
async fn notifies_after_commit_only() {
    let db = TestDb::new().await;
    let (wo, user, _) = work_order(&db).await;
    let mut listener = sqlx::postgres::PgListener::connect_with(&db.pool)
        .await
        .unwrap();
    listener.listen("matara_history").await.unwrap();
    let _ = tx::run(&db.pool, move |c| {
        Box::pin(async move {
            let mut locks = Locks::new();
            history::append(c, &mut locks, &[event(wo, user, "accepted")]).await?;
            Err::<(), _>(ApiError::conflict("no"))
        })
    })
    .await;
    tx::run(&db.pool, move |c| {
        Box::pin(async move {
            let mut locks = Locks::new();
            history::append(
                c,
                &mut locks,
                &[event(wo, user, "accepted"), event(wo, user, "accepted")],
            )
            .await
        })
    })
    .await
    .unwrap();
    let n = tokio::time::timeout(std::time::Duration::from_secs(5), listener.recv())
        .await
        .expect("a notification")
        .unwrap();
    assert_eq!(
        n.payload(),
        format!("{wo}:2"),
        "first notification is the committed one, with its last seq"
    );
}
