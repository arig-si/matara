//! `matara owner-token` (ADR-0025): the binary, run against a fresh database with the engine's own environment,
//! makes the Owner's named token once, leaves it alone on every later run, replaces it only when asked, and makes
//! nothing when the deployment configured no Owner.

mod support;

use axum::{
    body::Body,
    http::{Method, Request, StatusCode},
};
use http_body_util::BodyExt;
use matara::{config::Config, http};
use serde_json::{Value, json};
use std::process::{Command, Output, Stdio};
use support::pg::TestDb;
use tower::ServiceExt;

/// The key of `Config::for_tests`, so the router below checks tokens the binary made.
const KEY: &str = "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8";
const OWNER: [(&str, &str); 3] = [
    ("MATARA_AUTH_PASSWORD_ENABLED", "true"),
    ("MATARA_BOOTSTRAP_ADMIN_EMAIL", "owner@example.test"),
    ("MATARA_BOOTSTRAP_ADMIN_PASSWORD", "a long enough password"),
];

fn command(db: &TestDb, env: &[(&str, &str)], args: &[&str]) -> Command {
    let mut cmd = Command::new(env!("CARGO_BIN_EXE_matara"));
    cmd.env_clear()
        .env("DATABASE_URL", db.url())
        .env("MATARA_BASE_URL", "http://localhost:8080")
        .env("MATARA_SECRET_KEY", KEY)
        .arg("owner-token")
        .args(args)
        .stdout(Stdio::piped())
        .stderr(Stdio::piped());
    for (k, v) in env {
        cmd.env(k, v);
    }
    cmd
}

fn run(db: &TestDb, env: &[(&str, &str)], args: &[&str]) -> Output {
    command(db, env, args).output().expect("run matara")
}

/// A successful run's JSON answer; its stderr is empty, so no token can leak there.
fn answer(out: &Output) -> Value {
    assert!(
        out.status.success(),
        "exit {}: {}",
        out.status,
        String::from_utf8_lossy(&out.stderr)
    );
    assert!(
        out.stderr.is_empty(),
        "{}",
        String::from_utf8_lossy(&out.stderr)
    );
    serde_json::from_slice(&out.stdout).expect("stdout is one JSON object")
}

async fn count(db: &TestDb, table: &str) -> i64 {
    sqlx::query_scalar(sqlx::AssertSqlSafe(format!("SELECT count(*) FROM {table}")))
        .fetch_one(&db.pool)
        .await
        .unwrap()
}

/// The REST API over the same database, for checking what a token may do.
struct Api(axum::Router);

impl Api {
    fn new(db: &TestDb) -> Api {
        let state = http::AppState::new(db.pool.clone(), Config::for_tests(&db.url()));
        Api(http::router(state))
    }

    async fn call(
        &self,
        method: Method,
        path: &str,
        token: &str,
        body: Option<Value>,
    ) -> (StatusCode, Value) {
        let mut b = Request::builder()
            .method(method)
            .uri(format!("/rest/v1{path}"))
            .header("authorization", format!("Bearer {token}"))
            .header("idempotency-key", uuid::Uuid::now_v7().to_string());
        if body.is_some() {
            b = b.header("content-type", "application/json");
        }
        let req = b
            .body(body.map_or_else(Body::empty, |v| Body::from(v.to_string())))
            .unwrap();
        let resp = self.0.clone().oneshot(req).await.unwrap();
        let status = resp.status();
        let bytes = resp.into_body().collect().await.unwrap().to_bytes();
        (
            status,
            serde_json::from_slice(&bytes).unwrap_or(Value::Null),
        )
    }
}

fn s(v: &Value) -> &str {
    v.as_str().unwrap_or_else(|| panic!("not a string: {v}"))
}

#[tokio::test]
async fn makes_the_owners_token_on_a_fresh_database_once_and_replaces_it_only_when_asked() {
    let db = TestDb::empty().await;

    let first = answer(&run(&db, &OWNER, &["--name", "matara-cli"]));
    assert_eq!(first["status"], "created");
    assert_eq!(first["name"], "matara-cli");
    assert_eq!(
        first["scopes"],
        json!(["read", "work", "outcomes:write", "floors:write", "admin"]),
        "every scope of the Owner's role"
    );
    let token = s(&first["token"]).to_owned();
    assert!(token.starts_with("mtr_"));

    let api = Api::new(&db);
    let (status, me) = api.call(Method::GET, "/me", &token, None).await;
    assert_eq!(status, StatusCode::OK, "{me}");
    assert_eq!(me["role"], "owner");
    assert_eq!(me["email"], "owner@example.test");
    // what `matara local up` does next with it: matara-docker's own admin identity, over REST as today
    let (status, sa) = api
        .call(
            Method::POST,
            "/service_accounts",
            &token,
            Some(json!({"name": "matara-docker", "role": "admin"})),
        )
        .await;
    assert_eq!(status, StatusCode::CREATED, "{sa}");
    let (status, sa_token) = api
        .call(
            Method::POST,
            &format!("/service_accounts/{}/api_tokens", s(&sa["id"])),
            &token,
            Some(json!({"name": "matara-docker", "scopes": ["read", "admin"]})),
        )
        .await;
    assert_eq!(status, StatusCode::CREATED, "{sa_token}");

    // every later `local up`: nothing made, nothing changed, no secret printed
    let again = run(&db, &OWNER, &["--name", "matara-cli"]);
    assert!(!String::from_utf8_lossy(&again.stdout).contains("mtr_"));
    let again = answer(&again);
    assert_eq!(
        again,
        json!({"status": "exists", "id": first["id"], "name": "matara-cli"})
    );
    assert_eq!(count(&db, "users").await, 1, "one Owner");
    let owner_tokens: i64 =
        sqlx::query_scalar("SELECT count(*) FROM api_tokens WHERE user_id IS NOT NULL")
            .fetch_one(&db.pool)
            .await
            .unwrap();
    assert_eq!(owner_tokens, 1, "one Owner token after two runs");
    assert_eq!(
        api.call(Method::GET, "/me", &token, None).await.0,
        StatusCode::OK
    );

    // another name is another token; the first is untouched
    let other = answer(&run(&db, &OWNER, &["--name", "other"]));
    assert_eq!(other["status"], "created");
    assert_ne!(other["id"], first["id"]);

    // the CLI lost its token: it asks to replace, which revokes the old one by the Owner
    let replaced = answer(&run(&db, &OWNER, &["--name", "matara-cli", "--replace"]));
    assert_eq!(replaced["status"], "replaced");
    assert_eq!(replaced["revoked"], json!([first["id"]]));
    assert_ne!(replaced["id"], first["id"]);
    assert_eq!(
        api.call(Method::GET, "/me", &token, None).await.0,
        StatusCode::UNAUTHORIZED,
        "the replaced token no longer works"
    );
    let new_token = s(&replaced["token"]);
    assert_eq!(
        api.call(Method::GET, "/me", new_token, None).await.0,
        StatusCode::OK
    );
    assert_eq!(
        api.call(Method::GET, "/me", s(&other["token"]), None)
            .await
            .0,
        StatusCode::OK,
        "a token of another name is left alone"
    );
    let (by_kind, by_id): (String, uuid::Uuid) =
        sqlx::query_as("SELECT revoked_by_kind, revoked_by_id FROM api_tokens WHERE id = $1::uuid")
            .bind(s(&first["id"]))
            .fetch_one(&db.pool)
            .await
            .unwrap();
    assert_eq!(
        (by_kind.as_str(), by_id.to_string()),
        ("user", s(&me["id"]).to_owned())
    );

    // `--replace` with nothing to replace makes one
    let fresh = answer(&run(&db, &OWNER, &["--name", "third", "--replace"]));
    assert_eq!(fresh["status"], "created");
}

#[tokio::test]
async fn without_an_owner_it_makes_nothing() {
    let db = TestDb::empty().await;
    // the deployment did not configure a bootstrap Owner
    let out = run(&db, &[], &["--name", "matara-cli"]);
    assert_eq!(out.status.code(), Some(1));
    assert!(out.stdout.is_empty());
    let err = String::from_utf8_lossy(&out.stderr);
    assert!(err.contains("no Owner"), "{err}");
    assert_eq!(count(&db, "users").await, 0);
    assert_eq!(count(&db, "api_tokens").await, 0);
}

#[tokio::test]
async fn an_owner_made_another_way_gets_its_token_too() {
    let db = TestDb::new().await;
    // e.g. the first OIDC sign-in: the Owner exists, the bootstrap password variables are not set
    let owner = support::fixtures::insert_user(&db, "owner").await.unwrap();
    let out = answer(&run(&db, &[], &["--name", "matara-cli"]));
    assert_eq!(out["status"], "created");
    let holder: uuid::Uuid =
        sqlx::query_scalar("SELECT user_id FROM api_tokens WHERE id = $1::uuid")
            .bind(s(&out["id"]))
            .fetch_one(&db.pool)
            .await
            .unwrap();
    assert_eq!(holder, owner);
}

#[tokio::test]
async fn a_revoked_or_expired_token_of_the_name_does_not_count() {
    let db = TestDb::new().await;
    support::fixtures::insert_user(&db, "owner").await.unwrap();
    let first = answer(&run(&db, &[], &["--name", "matara-cli"]));
    sqlx::query("UPDATE api_tokens SET revoked_at = now() WHERE id = $1::uuid")
        .bind(s(&first["id"]))
        .execute(&db.pool)
        .await
        .unwrap();
    let second = answer(&run(&db, &[], &["--name", "matara-cli"]));
    assert_eq!(second["status"], "created", "a revoked token is not usable");
    assert_ne!(second["id"], first["id"]);
    sqlx::query(
        "UPDATE api_tokens SET expires_at = now() - interval '1 second' WHERE id = $1::uuid",
    )
    .bind(s(&second["id"]))
    .execute(&db.pool)
    .await
    .unwrap();
    let third = answer(&run(&db, &[], &["--name", "matara-cli"]));
    assert_eq!(third["status"], "created", "an expired token is not usable");
    assert_ne!(third["id"], second["id"]);
    assert_eq!(
        answer(&run(&db, &[], &["--name", "matara-cli"]))["status"],
        "exists"
    );
    assert_eq!(count(&db, "api_tokens").await, 3);
}

#[tokio::test]
async fn two_replace_runs_at_once_leave_one_live_token() {
    let db = TestDb::new().await;
    support::fixtures::insert_user(&db, "owner").await.unwrap();
    answer(&run(&db, &[], &["--name", "matara-cli"]));
    let args = ["--name", "matara-cli", "--replace"];
    let (a, b) = (
        command(&db, &[], &args).spawn().unwrap(),
        command(&db, &[], &args).spawn().unwrap(),
    );
    let (a, b) = (a.wait_with_output().unwrap(), b.wait_with_output().unwrap());
    assert_eq!(answer(&a)["status"], "replaced");
    assert_eq!(answer(&b)["status"], "replaced");
    let live: i64 = sqlx::query_scalar(
        "SELECT count(*) FROM api_tokens WHERE name = 'matara-cli' AND revoked_at IS NULL",
    )
    .fetch_one(&db.pool)
    .await
    .unwrap();
    assert_eq!(live, 1);
    assert_eq!(count(&db, "api_tokens").await, 3);
}

#[tokio::test]
async fn two_runs_at_once_make_one_token() {
    let db = TestDb::new().await;
    support::fixtures::insert_user(&db, "owner").await.unwrap();
    let (a, b) = (
        command(&db, &[], &["--name", "matara-cli"])
            .spawn()
            .unwrap(),
        command(&db, &[], &["--name", "matara-cli"])
            .spawn()
            .unwrap(),
    );
    let (a, b) = (a.wait_with_output().unwrap(), b.wait_with_output().unwrap());
    let mut statuses = [answer(&a)["status"].clone(), answer(&b)["status"].clone()];
    statuses.sort_by_key(|v| v.to_string());
    assert_eq!(statuses, [json!("created"), json!("exists")]);
    assert_eq!(count(&db, "api_tokens").await, 1);
}

#[tokio::test]
async fn bad_arguments_and_configuration_change_nothing() {
    let db = TestDb::empty().await;
    for args in [&[][..], &["--name"], &["--name", "x", "--force"]] {
        let out = run(&db, &OWNER, args);
        assert_eq!(out.status.code(), Some(2), "{args:?}");
        assert!(String::from_utf8_lossy(&out.stderr).contains("usage: matara owner-token"));
    }
    // a bad name is refused before anything is made: no migrations, no Owner, no token
    let long = "n".repeat(201);
    for name in ["", long.as_str()] {
        let out = run(&db, &OWNER, &["--name", name]);
        assert_eq!(out.status.code(), Some(1), "{name:?}");
        assert!(String::from_utf8_lossy(&out.stderr).contains("--name"));
        assert!(out.stdout.is_empty());
    }
    let tables: i64 =
        sqlx::query_scalar("SELECT count(*) FROM pg_tables WHERE schemaname = 'public'")
            .fetch_one(&db.pool)
            .await
            .unwrap();
    assert_eq!(tables, 0, "the database was not touched");
    // a missing secret key: the configuration error names the variable, nothing is touched
    let out = command(&db, &OWNER, &["--name", "x"])
        .env_remove("MATARA_SECRET_KEY")
        .output()
        .unwrap();
    assert_eq!(out.status.code(), Some(1));
    assert!(String::from_utf8_lossy(&out.stderr).contains("MATARA_SECRET_KEY"));
}
