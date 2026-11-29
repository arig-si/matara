//! SPEC §1.3: one error format for every error.

mod support;

use axum::{Json, http::Method};
use matara::http::AppState;
use serde_json::{Value, json};
use support::app::{Reply, TestApp};
use utoipa_axum::{router::OpenApiRouter, routes};

#[utoipa::path(post, path = "/test/echo", operation_id = "testEcho",
    responses((status = 200, description = "Echoes the body")))]
async fn echo(
    matara::http::extract::Json(body): matara::http::extract::Json<EchoBody>,
) -> Json<Value> {
    Json(json!({"title": body.title}))
}

#[derive(serde::Deserialize, utoipa::ToSchema)]
#[serde(deny_unknown_fields)]
struct EchoBody {
    title: String,
    #[allow(dead_code)]
    #[schema(value_type = Option<String>)]
    amount_nano: Option<matara::domain::nano::Nano>,
}

#[utoipa::path(get, path = "/test/panic", operation_id = "testPanic",
    responses((status = 200, description = "Never")))]
async fn boom() -> Json<Value> {
    panic!("secret internal detail");
}

#[utoipa::path(get, path = "/test/slow", operation_id = "testSlow",
    responses((status = 200, description = "Too slow")))]
async fn slow() -> Json<Value> {
    tokio::time::sleep(std::time::Duration::from_secs(5)).await;
    Json(json!({}))
}

async fn app() -> TestApp {
    let extra: OpenApiRouter<AppState> = OpenApiRouter::new()
        .routes(routes!(echo))
        .routes(routes!(boom))
        .routes(routes!(slow));
    TestApp::with(extra, |c| {
        c.max_body_bytes = 2 * 1024 * 1024;
        c.request_timeout = std::time::Duration::from_millis(300);
    })
    .await
}

fn assert_problem(r: &Reply, status: u16, code: &str, instance: &str) -> Value {
    assert_eq!(
        r.status.as_u16(),
        status,
        "{}",
        String::from_utf8_lossy(&r.body)
    );
    assert_eq!(r.header("content-type"), "application/problem+json");
    assert!(!r.header("x-request-id").is_empty());
    let p = r.json();
    assert_eq!(p["status"], status);
    assert_eq!(p["code"], code);
    assert_eq!(p["type"], format!("/problems/{code}"));
    assert_eq!(p["instance"], instance);
    assert!(p["title"].as_str().is_some_and(|t| !t.is_empty()));
    assert!(p["detail"].is_string());
    p
}

#[tokio::test]
async fn spec_1_3_unknown_route_is_a_404_problem() {
    let app = app().await;
    for path in [
        "/rest/v1/does-not-exist",
        "/rest/v1/",
        "/rest/v1",
        "/websocket/v1/nope",
        "/nothing",
        "/",
    ] {
        let r = app.get(path).await;
        assert_problem(&r, 404, "not_found", path.split('?').next().unwrap());
    }
}

#[tokio::test]
async fn spec_1_3_malformed_json_is_400_invalid_body() {
    let app = app().await;
    for body in [
        "{",
        "not json",
        "[]",
        "\"s\"",
        "",
        "{\"title\":\"a\"} trailing",
    ] {
        let r = app.post_json("/rest/v1/test/echo", body).await;
        assert_problem(&r, 400, "invalid_body", "/rest/v1/test/echo");
    }
}

#[tokio::test]
async fn spec_1_1_field_errors_name_the_field() {
    let app = app().await;
    let r = app
        .post_json("/rest/v1/test/echo", r#"{"title":"x","bogus":1}"#)
        .await;
    let p = assert_problem(&r, 422, "invalid_field", "/rest/v1/test/echo");
    assert_eq!(
        p["errors"][0],
        json!({"pointer": "/bogus", "code": "unknown_field", "detail": "bogus is not a known field"})
    );
    let r = app.post_json("/rest/v1/test/echo", "{}").await;
    let p = assert_problem(&r, 422, "invalid_field", "/rest/v1/test/echo");
    assert_eq!(p["errors"][0]["pointer"], "/title");
    assert_eq!(p["errors"][0]["code"], "required");
    let r = app
        .post_json("/rest/v1/test/echo", r#"{"title":"x","amount_nano":1.5}"#)
        .await;
    let p = assert_problem(&r, 422, "invalid_field", "/rest/v1/test/echo");
    assert_eq!(p["errors"][0]["pointer"], "/amount_nano");
}

#[tokio::test]
async fn spec_1_3_valid_body_passes() {
    let app = app().await;
    let r = app
        .post_json(
            "/rest/v1/test/echo",
            r#"{"title":"hello","amount_nano":"5"}"#,
        )
        .await;
    assert_eq!(r.status, 200);
    assert_eq!(r.json(), json!({"title": "hello"}));
    assert_eq!(r.header("content-type"), "application/json");
}

#[tokio::test]
async fn spec_1_3_wrong_method_is_405_with_allow() {
    let app = app().await;
    let r = app
        .request(Method::GET, "/rest/v1/test/echo", &[], None)
        .await;
    assert_problem(&r, 405, "method_not_allowed", "/rest/v1/test/echo");
    assert!(
        r.header("allow").contains("POST"),
        "Allow: {}",
        r.header("allow")
    );
    let r = app.request(Method::POST, "/healthz", &[], None).await;
    assert_problem(&r, 405, "method_not_allowed", "/healthz");
}

#[tokio::test]
async fn spec_1_3_unsupported_media_type_is_415() {
    let app = app().await;
    for ct in [
        "text/plain",
        "application/x-www-form-urlencoded",
        "application/xml",
    ] {
        let r = app
            .request(
                Method::POST,
                "/rest/v1/test/echo",
                &[("content-type", ct)],
                Some("{}"),
            )
            .await;
        assert_problem(&r, 415, "unsupported_media_type", "/rest/v1/test/echo");
    }
    // a body without any content type is also refused as unsupported
    let r = app
        .request(
            Method::POST,
            "/rest/v1/test/echo",
            &[],
            Some("{\"title\":\"x\"}"),
        )
        .await;
    assert_problem(&r, 415, "unsupported_media_type", "/rest/v1/test/echo");
    // charset parameters and +json types are fine
    let r = app
        .request(
            Method::POST,
            "/rest/v1/test/echo",
            &[("content-type", "application/json; charset=utf-8")],
            Some("{\"title\":\"x\"}"),
        )
        .await;
    assert_eq!(r.status, 200);
}

#[tokio::test]
async fn spec_1_2_body_over_the_limit_is_413() {
    let app = TestApp::with(OpenApiRouter::new().routes(routes!(echo)), |c| {
        c.max_body_bytes = 2 * 1024 * 1024
    })
    .await;
    let big = format!(r#"{{"title":"{}"}}"#, "a".repeat(2 * 1024 * 1024));
    let r = app.post_json("/rest/v1/test/echo", &big).await;
    assert_problem(&r, 413, "payload_too_large", "/rest/v1/test/echo");
    let just_under = format!(r#"{{"title":"{}"}}"#, "a".repeat(2 * 1024 * 1024 - 20));
    assert_eq!(
        app.post_json("/rest/v1/test/echo", &just_under)
            .await
            .status,
        200
    );
}

#[tokio::test]
async fn spec_1_3_panic_is_a_500_problem_without_details() {
    let app = app().await;
    let r = app.get("/rest/v1/test/panic").await;
    let p = assert_problem(&r, 500, "internal_error", "/rest/v1/test/panic");
    assert!(!String::from_utf8_lossy(&r.body).contains("secret internal detail"));
    assert_eq!(p["detail"], "An internal error occurred.");
    // the process keeps serving
    assert_eq!(app.get("/healthz").await.status, 200);
}

#[tokio::test]
async fn spec_1_3_a_slow_request_times_out_as_503_unavailable() {
    let app = app().await;
    let r = app.get("/rest/v1/test/slow").await;
    assert_problem(&r, 503, "unavailable", "/rest/v1/test/slow");
}

#[tokio::test]
async fn spec_1_3_accept_excluding_json_is_406() {
    let app = app().await;
    let r = app
        .request(
            Method::GET,
            "/rest/v1/openapi.json",
            &[("accept", "text/html")],
            None,
        )
        .await;
    assert_problem(&r, 406, "not_acceptable", "/rest/v1/openapi.json");
    for ok in [
        "application/json",
        "*/*",
        "text/html, application/json;q=0.9",
        "application/problem+json",
    ] {
        let r = app
            .request(
                Method::GET,
                "/rest/v1/openapi.json",
                &[("accept", ok)],
                None,
            )
            .await;
        assert_eq!(r.status, 200, "{ok}");
    }
}

#[tokio::test]
async fn spec_1_3_request_id_is_generated_or_echoed_when_valid() {
    let app = app().await;
    let r = app.get("/healthz").await;
    assert_eq!(r.header("x-request-id").len(), 36);
    let r = app
        .request(
            Method::GET,
            "/healthz",
            &[("x-request-id", "client-id-1")],
            None,
        )
        .await;
    assert_eq!(r.header("x-request-id"), "client-id-1");
    let r = app
        .request(
            Method::GET,
            "/nope",
            &[("x-request-id", "client-id-2")],
            None,
        )
        .await;
    assert_eq!(
        r.header("x-request-id"),
        "client-id-2",
        "Problems carry it too"
    );
    let long = "a".repeat(65);
    let r = app
        .request(Method::GET, "/healthz", &[("x-request-id", &long)], None)
        .await;
    assert_ne!(r.header("x-request-id"), long);
    assert_eq!(r.header("x-request-id").len(), 36);
}

#[utoipa::path(post, path = "/test/slow-write", operation_id = "testSlowWrite",
    responses((status = 200, description = "Never")))]
async fn slow_write(
    axum::extract::State(state): axum::extract::State<AppState>,
) -> Result<Json<Value>, matara::http::problem::ApiError> {
    use matara::app::idempotent::{IdempotencyRequest, Stored, idempotent};
    let req = IdempotencyRequest::new(
        std::sync::Arc::new(matara::crypto::Keys::derive(&[7u8; 32])),
        "user:t",
        "slow-key",
        "POST",
        "/test/slow-write",
        b"{}",
    );
    idempotent(&state.pool, std::time::Duration::from_secs(86_400), &req, |c| {
        Box::pin(async move {
            sqlx::query("INSERT INTO outcomes (id, name, created_by_kind, created_by_id, created_at, updated_at) VALUES (gen_random_uuid(), 'slow', 'user', gen_random_uuid(), now(), now())")
                .execute(&mut *c)
                .await?;
            sqlx::query("SELECT pg_sleep(5)").execute(c).await?;
            Ok(Stored { status: 200, body: None })
        })
    })
    .await?;
    Ok(Json(json!({})))
}

#[tokio::test]
async fn spec_1_3_a_write_that_times_out_leaves_no_row_and_no_idempotency_key() {
    let extra: OpenApiRouter<AppState> = OpenApiRouter::new().routes(routes!(slow_write));
    let app = TestApp::with(extra, |c| {
        c.request_timeout = std::time::Duration::from_millis(400)
    })
    .await;
    let r = app.post_json("/rest/v1/test/slow-write", "{}").await;
    assert_problem(&r, 503, "unavailable", "/rest/v1/test/slow-write");
    // the dropped transaction rolls back; give the connection a moment to do so
    for _ in 0..40 {
        let rows: i64 = sqlx::query_scalar(
            "SELECT (SELECT count(*) FROM outcomes) + (SELECT count(*) FROM idempotency_keys)",
        )
        .fetch_one(&app.db.pool)
        .await
        .unwrap();
        if rows == 0 {
            return;
        }
        tokio::time::sleep(std::time::Duration::from_millis(100)).await;
    }
    panic!("the timed-out write left a row or an idempotency key behind");
}
