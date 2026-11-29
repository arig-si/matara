//! SPEC §5.6: `/healthz` and `/readyz`.

mod support;

use axum::http::Method;
use matara::{config::Config, http};
use serde_json::json;
use support::{app::TestApp, pg::TestDb};

#[tokio::test]
async fn healthz_answers_200_without_touching_the_database() {
    let app = TestApp::new().await;
    app.state.pool.close().await;
    let r = app.get("/healthz").await;
    assert_eq!(r.status, 200);
    assert_eq!(r.json(), json!({"status": "ok"}));
    assert_eq!(
        app.request(Method::HEAD, "/healthz", &[], None)
            .await
            .status,
        200
    );
}

#[tokio::test]
async fn readyz_is_200_with_the_database_reachable_and_migrations_applied() {
    let app = TestApp::new().await;
    let r = app.get("/readyz").await;
    assert_eq!(r.status, 200, "{}", String::from_utf8_lossy(&r.body));
    assert_eq!(
        r.json(),
        json!({"status": "ready", "checks": {"database": "ok", "migrations": "ok", "oidc": "disabled"}})
    );
}

#[tokio::test]
async fn readyz_is_503_unavailable_when_migrations_are_not_applied() {
    let db = TestDb::empty().await;
    let state = http::AppState::new(db.pool.clone(), Config::for_tests(&db.url()));
    let app = TestApp {
        router: http::router(state.clone()),
        state,
        db,
    };
    let r = app.get("/readyz").await;
    assert_eq!(r.status, 503);
    assert_eq!(r.header("content-type"), "application/problem+json");
    let p = r.json();
    assert_eq!(p["code"], "unavailable");
    assert_eq!(p["instance"], "/readyz");
    assert_eq!(p["checks"]["database"], "ok");
    assert_eq!(p["checks"]["migrations"], "failed");

    matara::store::migrate(&app.state.pool).await.unwrap();
    assert_eq!(app.get("/readyz").await.status, 200);
}

#[tokio::test]
async fn readyz_is_503_when_a_migration_changed_or_an_unknown_one_is_applied() {
    let app = TestApp::new().await;
    let pool = &app.state.pool;
    let real: Vec<(i64, Vec<u8>)> =
        sqlx::query_as("SELECT version, checksum FROM _sqlx_migrations")
            .fetch_all(pool)
            .await
            .unwrap();

    sqlx::query("UPDATE _sqlx_migrations SET checksum = '\\x00'::bytea")
        .execute(pool)
        .await
        .unwrap();
    assert_eq!(
        app.get("/readyz").await.json()["checks"]["migrations"],
        "failed"
    );
    for (version, checksum) in &real {
        sqlx::query("UPDATE _sqlx_migrations SET checksum = $1 WHERE version = $2")
            .bind(checksum)
            .bind(version)
            .execute(pool)
            .await
            .unwrap();
    }
    assert_eq!(app.get("/readyz").await.status, 200);

    sqlx::query("INSERT INTO _sqlx_migrations (version, description, success, checksum, execution_time) VALUES (999, 'x', true, '\\x00', 1)")
        .execute(pool)
        .await
        .unwrap();
    let r = app.get("/readyz").await;
    assert_eq!(r.status, 503);
    assert_eq!(r.json()["checks"]["migrations"], "failed");
}

#[tokio::test]
async fn readyz_is_503_when_the_database_is_unreachable() {
    let app = TestApp::new().await;
    app.state.pool.close().await;
    let r = app.get("/readyz").await;
    assert_eq!(r.status, 503);
    assert_eq!(r.json()["checks"]["database"], "failed");
    assert_eq!(r.json()["code"], "unavailable");
}
