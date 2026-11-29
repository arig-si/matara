//! SPEC §1.5 / ADR-0006: idempotency store and wrapper.

mod support;

use axum::{
    extract::State,
    http::{HeaderMap, Method},
};
use futures_util::future::BoxFuture;
use matara::{
    app::idempotent::{IdempotencyRequest, Stored, fingerprint, idempotent},
    domain::{error::Code, principal::Role},
    http::{
        AppState, IdempotentReply,
        extract::{IdempotencyKey, Json},
        problem::ApiError,
    },
    store::idempotency,
};
use serde_json::json;
use std::{
    sync::{
        Arc,
        atomic::{AtomicU32, Ordering},
    },
    time::Duration,
};
use support::{app::TestApp, pg::TestDb, test_principal};
use time::OffsetDateTime;
use utoipa_axum::{router::OpenApiRouter, routes};
use uuid::Uuid;

fn test_keys() -> Arc<matara::crypto::Keys> {
    Arc::new(matara::crypto::Keys::derive(&[7u8; 32]))
}

const TTL: Duration = Duration::from_secs(24 * 3600);

fn request(actor: &str, key: &str, body: &str) -> IdempotencyRequest {
    IdempotencyRequest::new(test_keys(), actor, key, "POST", "/things", body.as_bytes())
}

/// Gives a closure the signature `idempotent` wants: closures only get the higher-ranked lifetime when they are
/// written where the bound is known.
fn act<F>(f: F) -> F
where
    F: for<'c> Fn(&'c mut sqlx::PgConnection) -> BoxFuture<'c, Result<Stored, ApiError>>
        + Send
        + Sync
        + 'static,
{
    f
}

fn ok_action()
-> impl for<'c> Fn(&'c mut sqlx::PgConnection) -> BoxFuture<'c, Result<Stored, ApiError>>
+ Send
+ Sync
+ 'static {
    act(|_| {
        Box::pin(async {
            Ok(Stored {
                status: 200,
                body: None,
            })
        })
    })
}

async fn insert_outcome(conn: &mut sqlx::PgConnection, name: &str) -> Result<(), sqlx::Error> {
    sqlx::query("INSERT INTO outcomes (id, name, created_by_kind, created_by_id, created_at, updated_at) VALUES ($1, $2, 'user', $1, now(), now())")
        .bind(Uuid::now_v7())
        .bind(name)
        .execute(conn)
        .await?;
    Ok(())
}

async fn outcomes(db: &TestDb, name: &str) -> i64 {
    sqlx::query_scalar("SELECT count(*) FROM outcomes WHERE name = $1")
        .bind(name)
        .fetch_one(&db.pool)
        .await
        .unwrap()
}

async fn keys(db: &TestDb) -> i64 {
    sqlx::query_scalar("SELECT count(*) FROM idempotency_keys")
        .fetch_one(&db.pool)
        .await
        .unwrap()
}

#[tokio::test]
async fn first_request_runs_once_and_a_repeat_replays_the_stored_response() {
    let db = TestDb::new().await;
    let runs = Arc::new(AtomicU32::new(0));
    let req = request("user:a", "k1", r#"{"name":"x"}"#);
    let make = || {
        let runs = runs.clone();
        act(move |c| {
            let runs = runs.clone();
            Box::pin(async move {
                runs.fetch_add(1, Ordering::SeqCst);
                insert_outcome(c, "once").await?;
                Ok(Stored {
                    status: 201,
                    body: Some(json!({"id": "abc"})),
                })
            })
        })
    };
    let first = idempotent(&db.pool, TTL, &req, make()).await.unwrap();
    assert!(!first.replayed);
    assert_eq!(
        (first.response.status, first.response.body.clone()),
        (201, Some(json!({"id": "abc"})))
    );
    let second = idempotent(&db.pool, TTL, &req, make()).await.unwrap();
    assert!(second.replayed);
    assert_eq!(second.response, first.response);
    assert_eq!(runs.load(Ordering::SeqCst), 1);
    assert_eq!(outcomes(&db, "once").await, 1);
}

#[tokio::test]
async fn same_key_with_another_request_is_422_idempotency_key_reused() {
    let db = TestDb::new().await;
    idempotent(
        &db.pool,
        TTL,
        &request("user:a", "k", r#"{"name":"x"}"#),
        ok_action(),
    )
    .await
    .unwrap();
    let e = idempotent(
        &db.pool,
        TTL,
        &request("user:a", "k", r#"{"name":"y"}"#),
        ok_action(),
    )
    .await
    .unwrap_err();
    assert_eq!((e.code, e.status), (Code::IdempotencyKeyReused, 422));
    // another route is another request too
    let other = IdempotencyRequest::new(
        test_keys(),
        "user:a",
        "k",
        "POST",
        "/other",
        br#"{"name":"x"}"#,
    );
    assert_eq!(
        idempotent(&db.pool, TTL, &other, ok_action())
            .await
            .unwrap_err()
            .code,
        Code::IdempotencyKeyReused
    );
}

#[tokio::test]
async fn keys_belong_to_the_actor() {
    let db = TestDb::new().await;
    let runs = Arc::new(AtomicU32::new(0));
    for actor in ["user:a", "user:b", "service_account:a"] {
        let runs = runs.clone();
        let action = act(move |_| {
            let runs = runs.clone();
            Box::pin(async move {
                runs.fetch_add(1, Ordering::SeqCst);
                Ok(Stored {
                    status: 200,
                    body: None,
                })
            })
        });
        assert!(
            !idempotent(&db.pool, TTL, &request(actor, "same", "{}"), action)
                .await
                .unwrap()
                .replayed
        );
    }
    assert_eq!(runs.load(Ordering::SeqCst), 3);
}

#[tokio::test]
async fn a_refusal_is_stored_and_its_effects_are_rolled_back() {
    let db = TestDb::new().await;
    let runs = Arc::new(AtomicU32::new(0));
    let req = request("user:a", "k", "{}");
    let make = || {
        let runs = runs.clone();
        act(move |c| {
            let runs = runs.clone();
            Box::pin(async move {
                runs.fetch_add(1, Ordering::SeqCst);
                insert_outcome(c, "refused").await?;
                Err(ApiError::conflict("name taken"))
            })
        })
    };
    let first = idempotent(&db.pool, TTL, &req, make()).await.unwrap_err();
    assert_eq!((first.code, first.status), (Code::Conflict, 409));
    assert!(first.headers.is_empty());
    assert_eq!(
        outcomes(&db, "refused").await,
        0,
        "action effects rolled back"
    );
    assert_eq!(keys(&db).await, 1, "key row committed with the refusal");

    let again = idempotent(&db.pool, TTL, &req, make()).await.unwrap_err();
    assert_eq!((again.code, again.status), (Code::Conflict, 409));
    assert_eq!(again.body(), first.body(), "same Problem as the first time");
    assert!(
        again
            .headers
            .iter()
            .any(|(k, v)| k == "idempotent-replayed" && v == "true")
    );
    assert_eq!(runs.load(Ordering::SeqCst), 1);
}

#[tokio::test]
async fn a_server_error_rolls_back_everything_including_the_key() {
    let db = TestDb::new().await;
    let req = request("user:a", "k", "{}");
    let failing = act(|c| {
        Box::pin(async move {
            insert_outcome(c, "boom").await?;
            Err(ApiError::internal())
        })
    });
    assert_eq!(
        idempotent(&db.pool, TTL, &req, failing)
            .await
            .unwrap_err()
            .status,
        500
    );
    assert_eq!((outcomes(&db, "boom").await, keys(&db).await), (0, 0));
    // the client retries: the action runs again
    assert!(
        !idempotent(&db.pool, TTL, &req, ok_action())
            .await
            .unwrap()
            .replayed
    );
}

#[tokio::test]
async fn a_database_error_inside_the_action_is_contained_by_the_savepoint() {
    let db = TestDb::new().await;
    let req = request("user:a", "k", "{}");
    let action = act(|c| {
        Box::pin(async move {
            // a unique violation poisons the transaction unless it is rolled back to the savepoint
            sqlx::query("INSERT INTO history_seq (id, last) VALUES (1, 0)")
                .execute(c)
                .await
                .map_err(|_| ApiError::conflict("duplicate"))?;
            Ok(Stored {
                status: 200,
                body: None,
            })
        })
    });
    let e = idempotent(&db.pool, TTL, &req, action).await.unwrap_err();
    assert_eq!(e.status, 409);
    assert_eq!(keys(&db).await, 1);
}

#[tokio::test]
async fn concurrent_duplicates_take_effect_exactly_once() {
    let db = TestDb::new().await;
    let runs = Arc::new(AtomicU32::new(0));
    let mut tasks = Vec::new();
    for _ in 0..8 {
        let (pool, runs) = (db.pool.clone(), runs.clone());
        tasks.push(tokio::spawn(async move {
            let req = request("user:a", "same-key", r#"{"a":1}"#);
            let action = act(move |c| {
                let runs = runs.clone();
                Box::pin(async move {
                    runs.fetch_add(1, Ordering::SeqCst);
                    tokio::time::sleep(Duration::from_millis(150)).await;
                    insert_outcome(c, "race").await?;
                    Ok(Stored {
                        status: 201,
                        body: Some(json!({"n": 1})),
                    })
                })
            });
            idempotent(&pool, TTL, &req, action).await
        }));
    }
    let mut replays = 0;
    for t in tasks {
        let o = t.await.unwrap().unwrap();
        assert_eq!(
            (o.response.status, o.response.body),
            (201, Some(json!({"n": 1})))
        );
        replays += u32::from(o.replayed);
    }
    assert_eq!(runs.load(Ordering::SeqCst), 1);
    assert_eq!(replays, 7);
    assert_eq!(outcomes(&db, "race").await, 1);
}

#[tokio::test]
async fn keys_expire_after_the_ttl_and_the_purge_deletes_them() {
    let db = TestDb::new().await;
    idempotent(&db.pool, TTL, &request("user:a", "k", "{}"), ok_action())
        .await
        .unwrap();
    let secs: f64 = sqlx::query_scalar(
        "SELECT extract(epoch FROM expires_at - created_at)::float8 FROM idempotency_keys",
    )
    .fetch_one(&db.pool)
    .await
    .unwrap();
    assert!((secs - 86_400.0).abs() < 1.0, "{secs}");
    let now = OffsetDateTime::now_utc();
    assert_eq!(idempotency::purge_expired(&db.pool, now).await.unwrap(), 0);
    assert_eq!(
        idempotency::purge_expired(&db.pool, now + time::Duration::hours(25))
            .await
            .unwrap(),
        1
    );
    assert_eq!(keys(&db).await, 0);
}

#[test]
fn fingerprint_is_over_canonical_json() {
    let a = fingerprint(
        &test_keys(),
        "POST",
        "/x/{id}",
        br#"{"b": 2, "a": [1, {"d":4,"c":3}]}"#,
    );
    let b = fingerprint(
        &test_keys(),
        "POST",
        "/x/{id}",
        br#"{"a":[1,{"c":3,"d":4}],"b":2}"#,
    );
    assert_eq!(a, b, "key order and whitespace do not matter");
    assert_ne!(
        a,
        fingerprint(
            &test_keys(),
            "PUT",
            "/x/{id}",
            br#"{"a":[1,{"c":3,"d":4}],"b":2}"#
        )
    );
    assert_ne!(
        a,
        fingerprint(
            &test_keys(),
            "POST",
            "/x/{other}",
            br#"{"a":[1,{"c":3,"d":4}],"b":2}"#
        )
    );
    assert_ne!(
        a,
        fingerprint(
            &test_keys(),
            "POST",
            "/x/{id}",
            br#"{"a":[1,{"c":3,"d":5}],"b":2}"#
        )
    );
    assert_ne!(
        fingerprint(&test_keys(), "POST", "/r", b"raw one"),
        fingerprint(&test_keys(), "POST", "/r", b"raw two")
    );
    assert_eq!(
        fingerprint(&test_keys(), "POST", "/r", b""),
        fingerprint(&test_keys(), "POST", "/r", b"")
    );
}

// ---------------------------------------------------------------- over HTTP

#[derive(serde::Deserialize, utoipa::ToSchema)]
#[serde(deny_unknown_fields)]
struct Create {
    name: String,
}

#[utoipa::path(post, path = "/test/things", operation_id = "testCreateThing",
    params(("Idempotency-Key" = String, Header, description = "Required")),
    request_body = Create,
    responses((status = 201, description = "Created", body = serde_json::Value), (status = 409, description = "Name taken")))]
async fn create_thing(
    State(state): State<AppState>,
    headers: HeaderMap,
    key: IdempotencyKey,
    Json(body): Json<Create>,
) -> Result<IdempotentReply, ApiError> {
    // S1 resolves the Principal from the API Token; here a header picks the test Principal's key.
    let principal = test_principal(Role::Member);
    let actor = headers
        .get("x-test-actor")
        .and_then(|v| v.to_str().ok())
        .map(str::to_owned)
        .or_else(|| principal.actor_key())
        .unwrap();
    let canonical = serde_json::to_vec(&json!({"name": body.name})).unwrap();
    let req = IdempotencyRequest::new(
        state.keys.clone(),
        actor,
        key.0,
        "POST",
        "/test/things",
        &canonical,
    );
    let name = body.name;
    let action = act(move |c| {
        let name = name.clone();
        Box::pin(async move {
            let taken: i64 = sqlx::query_scalar("SELECT count(*) FROM outcomes WHERE name = $1")
                .bind(&name)
                .fetch_one(&mut *c)
                .await?;
            if taken > 0 {
                return Err(ApiError::conflict("name taken"));
            }
            insert_outcome(c, &name).await?;
            Ok(Stored {
                status: 201,
                body: Some(json!({"name": name})),
            })
        })
    });
    let outcome = idempotent(&state.pool, state.config.idempotency_ttl, &req, action).await?;
    Ok(IdempotentReply(outcome))
}

async fn http_app() -> TestApp {
    TestApp::with(OpenApiRouter::new().routes(routes!(create_thing)), |_| {}).await
}

async fn post(app: &TestApp, headers: &[(&str, &str)], body: &str) -> support::app::Reply {
    let mut h = vec![
        ("content-type", "application/json"),
        ("x-test-actor", "user:http"),
    ];
    h.extend_from_slice(headers);
    app.request(Method::POST, "/rest/v1/test/things", &h, Some(body))
        .await
}

#[tokio::test]
async fn spec_1_5_missing_key_is_400_and_a_bad_key_is_422() {
    let app = http_app().await;
    let r = post(&app, &[], r#"{"name":"a"}"#).await;
    assert_eq!(r.status, 400);
    assert_eq!(r.json()["code"], "idempotency_key_required");
    let r = post(
        &app,
        &[("idempotency-key", &"k".repeat(256))],
        r#"{"name":"a"}"#,
    )
    .await;
    assert_eq!(r.status, 422);
    let p = r.json();
    assert_eq!(p["code"], "invalid_field");
    assert_eq!(p["errors"][0]["code"], "too_long");
    assert_eq!(p["errors"][0]["pointer"], "Idempotency-Key");
    assert_eq!(p["errors"][0]["limit"], 255);
    let r = post(&app, &[("idempotency-key", "has space")], r#"{"name":"a"}"#).await;
    assert_eq!(r.status, 422);
    let r = post(
        &app,
        &[("idempotency-key", &"k".repeat(255))],
        r#"{"name":"a"}"#,
    )
    .await;
    assert_eq!(r.status, 201);
}

#[tokio::test]
async fn spec_1_5_replay_over_http_has_the_header_and_the_first_body() {
    let app = http_app().await;
    let first = post(&app, &[("idempotency-key", "k1")], r#"{"name":"a"}"#).await;
    assert_eq!(
        (first.status.as_u16(), first.header("idempotent-replayed")),
        (201, "")
    );
    let again = post(&app, &[("idempotency-key", "k1")], r#"{ "name" : "a" }"#).await;
    assert_eq!(
        (again.status.as_u16(), again.header("idempotent-replayed")),
        (201, "true")
    );
    assert_eq!(again.json(), first.json());
    let reused = post(&app, &[("idempotency-key", "k1")], r#"{"name":"b"}"#).await;
    assert_eq!(reused.status, 422);
    assert_eq!(reused.json()["code"], "idempotency_key_reused");
}

#[tokio::test]
async fn spec_1_5_a_replayed_refusal_over_http_is_the_same_problem() {
    let app = http_app().await;
    assert_eq!(
        post(&app, &[("idempotency-key", "a")], r#"{"name":"dup"}"#)
            .await
            .status,
        201
    );
    let first = post(&app, &[("idempotency-key", "b")], r#"{"name":"dup"}"#).await;
    assert_eq!(first.status, 409);
    assert_eq!(first.header("content-type"), "application/problem+json");
    let again = post(&app, &[("idempotency-key", "b")], r#"{"name":"dup"}"#).await;
    assert_eq!(
        (again.status.as_u16(), again.header("idempotent-replayed")),
        (409, "true")
    );
    assert_eq!(again.json(), first.json());
    assert_eq!(again.json()["instance"], "/rest/v1/test/things");
}

#[tokio::test]
async fn an_expired_key_that_is_not_yet_purged_counts_as_absent() {
    let db = TestDb::new().await;
    let now = OffsetDateTime::now_utc();
    let mut conn = db.pool.acquire().await.unwrap();
    let old = idempotency::claim(
        &mut conn,
        &test_keys(),
        "user:a",
        "k",
        b"one",
        now - time::Duration::hours(30),
        now - time::Duration::hours(6),
    )
    .await
    .unwrap();
    assert_eq!(old, idempotency::Claim::Fresh);
    // the TTL has passed but the purge has not run: the same key with another request starts afresh
    let again = idempotency::claim(
        &mut conn,
        &test_keys(),
        "user:a",
        "k",
        b"two",
        now,
        now + time::Duration::hours(24),
    )
    .await
    .unwrap();
    assert_eq!(again, idempotency::Claim::Fresh);
}

#[test]
fn the_fingerprint_is_keyed() {
    let (a, b) = (
        matara::crypto::Keys::derive(&[1u8; 32]),
        matara::crypto::Keys::derive(&[2u8; 32]),
    );
    let body = br#"{"password":"hunter2 hunter2"}"#;
    assert_ne!(
        fingerprint(&a, "PUT", "/users/1/password", body),
        fingerprint(&b, "PUT", "/users/1/password", body),
        "another secret key gives another fingerprint"
    );
    assert_eq!(
        fingerprint(&a, "PUT", "/x", body),
        fingerprint(&a, "PUT", "/x", body)
    );
}

#[tokio::test]
async fn a_stored_response_that_cannot_be_opened_is_an_error_not_a_second_run() {
    let db = TestDb::new().await;
    let now = OffsetDateTime::now_utc();
    let (a, b) = (
        matara::crypto::Keys::derive(&[1u8; 32]),
        matara::crypto::Keys::derive(&[2u8; 32]),
    );
    let mut conn = db.pool.acquire().await.unwrap();
    let exp = now + time::Duration::hours(24);
    let fp = fingerprint(&a, "POST", "/x", b"{}");
    assert_eq!(
        idempotency::claim(&mut conn, &a, "user:a", "k", &fp, now, exp)
            .await
            .unwrap(),
        idempotency::Claim::Fresh
    );
    let stored = Stored {
        status: 201,
        body: Some(json!({"secret": "mtr_visible_only_to_the_client"})),
    };
    idempotency::complete(&mut conn, &a, "user:a", "k", &stored)
        .await
        .unwrap();
    // the row holds ciphertext
    let raw: Vec<u8> = sqlx::query_scalar("SELECT response_body FROM idempotency_keys")
        .fetch_one(&mut *conn)
        .await
        .unwrap();
    assert!(!raw.windows(8).any(|w| w == b"mtr_visi"));
    // the right key replays it
    assert_eq!(
        idempotency::claim(&mut conn, &a, "user:a", "k", &fp, now, exp)
            .await
            .unwrap(),
        idempotency::Claim::Replay(stored)
    );
    // another key cannot open it: an error, never Fresh
    // (the same fingerprint bytes: a key change within the TTL would otherwise show as a reused key)
    let e = idempotency::claim(&mut conn, &b, "user:a", "k", &fp, now, exp)
        .await
        .unwrap_err();
    assert_eq!(e.status, 500);
    // moved to another (Actor, key): the associated data does not match
    sqlx::query("UPDATE idempotency_keys SET key = 'other'")
        .execute(&mut *conn)
        .await
        .unwrap();
    assert!(
        idempotency::claim(&mut conn, &a, "user:a", "other", &fp, now, exp)
            .await
            .is_err()
    );
}
