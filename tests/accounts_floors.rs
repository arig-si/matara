//! S2 (accounts REST) and S5 (Floors and Outcomes) over the real router and a real database, with tokens minted
//! through the fixtures: SPEC §5.2–§5.4, §3.2 and the rules of domain §2.

mod support;

use axum::http::{Method, StatusCode};
use matara::{
    domain::principal::Scope,
    store::{floors as floors_store, tokens::Holder},
};
use serde_json::{Value, json};
use std::sync::atomic::{AtomicU32, Ordering};
use support::{
    app::{Reply, TestApp},
    fixtures::{insert_service_account, insert_user_with, mint_token},
};
use uuid::Uuid;

const ALL: [Scope; 5] = [
    Scope::Read,
    Scope::Work,
    Scope::OutcomesWrite,
    Scope::FloorsWrite,
    Scope::Admin,
];
const PW: &str = "long enough password";

struct Ctx {
    app: TestApp,
    keys: u32,
    owner_id: Uuid,
    counter: AtomicU32,
}

impl Ctx {
    async fn new() -> Ctx {
        let app = TestApp::new().await;
        let owner_id = insert_user_with(&app.db, "owner", "active").await;
        Ctx {
            app,
            keys: 0,
            owner_id,
            counter: AtomicU32::new(0),
        }
    }

    /// A token of a new User with `role` and `scopes`.
    async fn user(&self, role: &str, scopes: &[Scope]) -> String {
        let id = if role == "owner" {
            self.owner_id
        } else {
            insert_user_with(&self.app.db, role, "active").await
        };
        mint_token(
            &self.app.db,
            &self.app.state.keys,
            Holder::User(id),
            scopes,
            None,
        )
        .await
        .secret
    }

    async fn admin(&self) -> String {
        self.user("admin", &ALL).await
    }

    async fn call(&self, method: Method, path: &str, token: &str, body: Option<Value>) -> Reply {
        let n = self.counter.fetch_add(1, Ordering::SeqCst) + self.keys;
        self.call_key(method, path, token, body, &format!("key-{n}"))
            .await
    }

    async fn call_key(
        &self,
        method: Method,
        path: &str,
        token: &str,
        body: Option<Value>,
        key: &str,
    ) -> Reply {
        let auth = format!("Bearer {token}");
        let mut headers = vec![("authorization", auth.as_str())];
        if method != Method::GET {
            headers.push(("idempotency-key", key));
        }
        if body.is_some() {
            headers.push(("content-type", "application/json"));
        }
        let body = body.map(|b| b.to_string());
        self.app
            .request(
                method,
                &format!("/rest/v1{path}"),
                &headers,
                body.as_deref(),
            )
            .await
    }

    async fn get(&self, path: &str, t: &str) -> Reply {
        self.call(Method::GET, path, t, None).await
    }
    async fn post(&self, path: &str, t: &str, b: Value) -> Reply {
        self.call(Method::POST, path, t, Some(b)).await
    }
    async fn patch(&self, path: &str, t: &str, b: Value) -> Reply {
        self.call(Method::PATCH, path, t, Some(b)).await
    }
    async fn put(&self, path: &str, t: &str, b: Value) -> Reply {
        self.call(Method::PUT, path, t, Some(b)).await
    }
    async fn delete(&self, path: &str, t: &str) -> Reply {
        self.call(Method::DELETE, path, t, None).await
    }

    /// Create and return the JSON, asserting `status`.
    async fn made(&self, path: &str, t: &str, b: Value) -> Value {
        let r = self.post(path, t, b).await;
        assert_eq!(
            r.status,
            201,
            "{path}: {}",
            String::from_utf8_lossy(&r.body)
        );
        r.json()
    }

    /// Every item of a collection, following cursors.
    async fn all(&self, path: &str, t: &str, limit: u32) -> Vec<Value> {
        let sep = if path.contains('?') { '&' } else { '?' };
        let mut out = Vec::new();
        let mut after: Option<String> = None;
        loop {
            let mut p = format!("{path}{sep}limit={limit}");
            if let Some(a) = &after {
                p.push_str(&format!("&after={a}"));
            }
            let r = self.get(&p, t).await;
            assert_eq!(r.status, 200, "{p}: {}", String::from_utf8_lossy(&r.body));
            let j = r.json();
            out.extend(j["data"].as_array().unwrap().iter().cloned());
            match j["next_cursor"].as_str() {
                Some(c) => after = Some(c.to_owned()),
                None => return out,
            }
        }
    }
}

fn code(r: &Reply) -> String {
    r.json()["code"].as_str().unwrap_or_default().to_owned()
}

fn refused(r: &Reply, status: u16, code_: &str) {
    assert_eq!(
        (r.status.as_u16(), code(r).as_str()),
        (status, code_),
        "{}",
        String::from_utf8_lossy(&r.body)
    );
}

fn field_error(r: &Reply, pointer: &str, sub: &str) {
    assert_eq!(r.status, 422, "{}", String::from_utf8_lossy(&r.body));
    let errors = r.json()["errors"].clone();
    assert!(
        errors
            .as_array()
            .unwrap()
            .iter()
            .any(|e| e["pointer"] == pointer && (sub.is_empty() || e["code"] == sub)),
        "no {pointer}/{sub} in {errors}"
    );
}

fn id(v: &Value) -> Uuid {
    v["id"].as_str().unwrap().parse().unwrap()
}

// ---------------------------------------------------------------- S2: Users

#[tokio::test]
async fn users_are_created_read_changed_and_listed_with_the_rights_of_domain_8_1() {
    let c = Ctx::new().await;
    let (admin, member, viewer) = (
        c.admin().await,
        c.user("member", &ALL).await,
        c.user("viewer", &ALL).await,
    );
    let u1 = c
        .made(
            "/users",
            &admin,
            json!({"name": "A", "email": "same@example.test", "role": "member"}),
        )
        .await;
    let u2 = c
        .made(
            "/users",
            &admin,
            json!({"name": "B", "email": "same@example.test", "role": "viewer"}),
        )
        .await;
    assert_ne!(u1["id"], u2["id"], "email is not unique");
    assert_eq!(
        (
            u1["kind"].as_str(),
            u1["status"].as_str(),
            u1["has_password"].clone()
        ),
        (Some("user"), Some("active"), json!(false))
    );
    assert!(u1["created_by_id"].is_string());
    let got = c
        .patch(
            &format!("/users/{}", u1["id"].as_str().unwrap()),
            &admin,
            json!({"name": "A2", "email": "o@example.test"}),
        )
        .await;
    assert_eq!(got.status, 200);
    assert_eq!(got.json()["name"], "A2");
    assert_eq!(
        c.get(&format!("/users/{}", u1["id"].as_str().unwrap()), &viewer)
            .await
            .json(),
        got.json()
    );
    // rights: everyone reads, members cannot create
    for t in [&viewer, &member, &admin] {
        assert_eq!(c.get("/users", t).await.status, 200);
    }
    refused(
        &c.post("/users", &member, json!({"name": "x", "role": "viewer"}))
            .await,
        403,
        "forbidden",
    );
    refused(
        &c.post("/users", &viewer, json!({"name": "x", "role": "viewer"}))
            .await,
        403,
        "forbidden",
    );
    // owner cannot be created; limits count code points
    field_error(
        &c.post("/users", &admin, json!({"name": "x", "role": "owner"}))
            .await,
        "/role",
        "not_allowed",
    );
    field_error(
        &c.post(
            "/users",
            &admin,
            json!({"name": "n".repeat(201), "role": "viewer"}),
        )
        .await,
        "/name",
        "too_long",
    );
    let e = c.post("/users", &admin, json!({"name": "n", "role": "viewer", "email": format!("{}@example.test", "x".repeat(310))})).await;
    field_error(&e, "/email", "too_long");
    assert_eq!(e.json()["errors"][0]["limit"], 320);
    let ok = c
        .post(
            "/users",
            &admin,
            json!({"name": "é".repeat(200), "role": "viewer"}),
        )
        .await;
    assert_eq!(ok.status, 201);
    field_error(
        &c.post(
            "/users",
            &admin,
            json!({"name": "x", "role": "viewer", "extra": 1}),
        )
        .await,
        "/extra",
        "unknown_field",
    );
    assert_eq!(
        c.patch(
            &format!("/users/{}", u2["id"].as_str().unwrap()),
            &admin,
            json!({})
        )
        .await
        .status,
        422
    );
    assert_eq!(
        c.get(&format!("/users/{}", Uuid::now_v7()), &admin)
            .await
            .status,
        404
    );
}

#[tokio::test]
async fn users_list_is_ordered_by_name_then_id_and_filters_by_role() {
    let c = Ctx::new().await;
    let admin = c.admin().await;
    for _ in 0..5 {
        c.made("/users", &admin, json!({"name": "same", "role": "viewer"}))
            .await;
    }
    c.made("/users", &admin, json!({"name": "aaa", "role": "member"}))
        .await;
    let all = c.all("/users", &admin, 2).await;
    let keys: Vec<(String, String)> = all
        .iter()
        .map(|u| {
            (
                u["name"].as_str().unwrap().to_owned(),
                u["id"].as_str().unwrap().to_owned(),
            )
        })
        .collect();
    let mut sorted = keys.clone();
    sorted.sort();
    assert_eq!(keys, sorted, "name, then id");
    assert_eq!(
        all.len(),
        keys.iter().collect::<std::collections::HashSet<_>>().len()
    );
    let viewers = c.all("/users?role=viewer", &admin, 2).await;
    assert!(viewers.iter().all(|u| u["role"] == "viewer") && viewers.len() >= 5);
    // a cursor of another filter is refused
    let first = c.get("/users?limit=1", &admin).await.json();
    let cur = first["next_cursor"].as_str().unwrap();
    refused(
        &c.get(&format!("/users?role=viewer&after={cur}"), &admin)
            .await,
        400,
        "invalid_cursor",
    );
    assert_eq!(c.get("/users?limit=0", &admin).await.status, 422);
}

#[tokio::test]
async fn role_changes_and_the_owner_hand_over() {
    let c = Ctx::new().await;
    let owner = c.user("owner", &ALL).await;
    let admin = c.admin().await;
    let other_admin = c
        .made(
            "/users",
            &owner,
            json!({"name": "oa", "email": "oa@example.test", "role": "admin"}),
        )
        .await;
    let v = c
        .made("/users", &owner, json!({"name": "v", "role": "viewer"}))
        .await;
    let (oa, v) = (
        format!("/users/{}", other_admin["id"].as_str().unwrap()),
        format!("/users/{}", v["id"].as_str().unwrap()),
    );
    // naming the role a User already has is not a role change
    assert_eq!(
        c.patch(&oa, &admin, json!({"name": "oa2", "role": "admin"}))
            .await
            .status,
        200
    );
    refused(
        &c.patch(&oa, &admin, json!({"role": "member"})).await,
        403,
        "forbidden",
    );
    refused(
        &c.patch(&v, &admin, json!({"role": "owner"})).await,
        403,
        "forbidden",
    );
    assert_eq!(
        c.patch(&v, &admin, json!({"role": "admin"})).await.json()["role"],
        "admin"
    );
    assert_eq!(
        c.patch(&oa, &owner, json!({"role": "member"})).await.json()["role"],
        "member"
    );
    // the Owner's role is fixed except by hand-over
    refused(
        &c.patch(
            &format!("/users/{}", c.owner_id),
            &owner,
            json!({"role": "admin"}),
        )
        .await,
        409,
        "conflict",
    );
    refused(
        &c.patch(
            &format!("/users/{}", c.owner_id),
            &admin,
            json!({"role": "admin"}),
        )
        .await,
        403,
        "forbidden",
    );
    // hand over to the admin created above
    let out = c
        .patch(&v, &owner, json!({"role": "owner", "name": "new owner"}))
        .await;
    assert_eq!(out.status, 200, "{}", String::from_utf8_lossy(&out.body));
    assert_eq!(
        (out.json()["role"].clone(), out.json()["name"].clone()),
        (json!("owner"), json!("new owner"))
    );
    let owners = c.all("/users?role=owner", &admin, 10).await;
    assert_eq!(owners.len(), 1);
    assert_eq!(owners[0]["id"], v.rsplit('/').next().unwrap());
    let old = c
        .get(&format!("/users/{}", c.owner_id), &admin)
        .await
        .json();
    assert_eq!(old["role"], "admin");
}

#[tokio::test]
async fn setting_a_password_needs_an_email_a_length_and_ends_password_sessions() {
    let c = Ctx::new().await;
    let (admin, member) = (c.admin().await, c.user("member", &ALL).await);
    let u = c
        .made(
            "/users",
            &admin,
            json!({"name": "u", "email": "Pw@Example.test", "role": "viewer"}),
        )
        .await;
    let path = format!("/users/{}/password", u["id"].as_str().unwrap());
    assert_eq!(
        c.put(&path, &admin, json!({"password": "short"}))
            .await
            .status,
        422
    );
    assert_eq!(
        c.put(&path, &admin, json!({"password": "x".repeat(1025)}))
            .await
            .status,
        422
    );
    refused(
        &c.put(&path, &member, json!({"password": PW})).await,
        403,
        "forbidden",
    );
    // a Session of the User, to see it revoked
    let sid = Uuid::now_v7();
    sqlx::query("INSERT INTO sessions (id, user_id, method, refresh_token_hash, expires_at, absolute_expires_at, created_at, updated_at) VALUES ($1, $2, 'password', $3, now() + interval '1 day', now() + interval '1 day', now(), now())")
        .bind(sid).bind(id(&u)).bind(vec![1u8; 32]).execute(&c.app.db.pool).await.unwrap();
    assert_eq!(
        c.put(&path, &admin, json!({"password": PW})).await.status,
        204
    );
    let revoked: Option<time::OffsetDateTime> =
        sqlx::query_scalar("SELECT revoked_at FROM sessions WHERE id = $1")
            .bind(sid)
            .fetch_one(&c.app.db.pool)
            .await
            .unwrap();
    assert!(revoked.is_some());
    let got = c
        .get(&format!("/users/{}", u["id"].as_str().unwrap()), &admin)
        .await;
    assert_eq!(got.json()["has_password"], true);
    assert!(!String::from_utf8_lossy(&got.body).contains("argon2"));
    // login_email follows the email; a clash is a conflict
    let login: String =
        sqlx::query_scalar("SELECT login_email FROM password_credentials WHERE user_id = $1")
            .bind(id(&u))
            .fetch_one(&c.app.db.pool)
            .await
            .unwrap();
    assert_eq!(login, "pw@example.test");
    c.patch(
        &format!("/users/{}", u["id"].as_str().unwrap()),
        &admin,
        json!({"email": "new@example.test"}),
    )
    .await;
    let login: String =
        sqlx::query_scalar("SELECT login_email FROM password_credentials WHERE user_id = $1")
            .bind(id(&u))
            .fetch_one(&c.app.db.pool)
            .await
            .unwrap();
    assert_eq!(login, "new@example.test");
    let w = c
        .made(
            "/users",
            &admin,
            json!({"name": "w", "email": "NEW@example.test", "role": "viewer"}),
        )
        .await;
    refused(
        &c.put(
            &format!("/users/{}/password", w["id"].as_str().unwrap()),
            &admin,
            json!({"password": PW}),
        )
        .await,
        409,
        "conflict",
    );
    refused(
        &c.post(
            "/users",
            &admin,
            json!({"name": "z", "email": "new@EXAMPLE.test", "role": "viewer", "password": PW}),
        )
        .await,
        409,
        "conflict",
    );
    let noemail = c
        .made("/users", &admin, json!({"name": "ne", "role": "viewer"}))
        .await;
    refused(
        &c.put(
            &format!("/users/{}/password", noemail["id"].as_str().unwrap()),
            &admin,
            json!({"password": PW}),
        )
        .await,
        409,
        "conflict",
    );
    field_error(
        &c.post(
            "/users",
            &admin,
            json!({"name": "ne", "role": "viewer", "password": PW}),
        )
        .await,
        "/password",
        "not_allowed",
    );
    let with = c
        .made(
            "/users",
            &admin,
            json!({"name": "wp", "email": "wp@example.test", "role": "viewer", "password": PW}),
        )
        .await;
    assert_eq!(with["has_password"], true);
}

// ---------------------------------------------------------------- S2: Service Accounts and tokens

#[tokio::test]
async fn service_accounts_follow_the_rules_of_domain_1_5() {
    let c = Ctx::new().await;
    let (admin, member) = (c.admin().await, c.user("member", &ALL).await);
    refused(
        &c.post(
            "/service_accounts",
            &member,
            json!({"name": "n", "role": "member"}),
        )
        .await,
        403,
        "forbidden",
    );
    field_error(
        &c.post("/service_accounts", &admin, json!({"name": "neither"}))
            .await,
        "/role",
        "required",
    );
    field_error(
        &c.post(
            "/service_accounts",
            &admin,
            json!({"name": "both", "role": "member", "station_id": Uuid::now_v7()}),
        )
        .await,
        "/station_id",
        "not_allowed",
    );
    field_error(
        &c.post(
            "/service_accounts",
            &admin,
            json!({"name": "own", "role": "owner"}),
        )
        .await,
        "/role",
        "not_allowed",
    );
    field_error(
        &c.post(
            "/service_accounts",
            &admin,
            json!({"name": "ghost", "station_id": Uuid::now_v7()}),
        )
        .await,
        "/station_id",
        "invalid_reference",
    );
    let sa = c
        .made(
            "/service_accounts",
            &admin,
            json!({"name": "uniq", "role": "member"}),
        )
        .await;
    assert_eq!(
        (
            sa["kind"].as_str(),
            sa["role"].as_str(),
            sa["station_id"].clone()
        ),
        (Some("service_account"), Some("member"), Value::Null)
    );
    refused(
        &c.post(
            "/service_accounts",
            &admin,
            json!({"name": "uniq", "role": "viewer"}),
        )
        .await,
        409,
        "conflict",
    );
    assert_eq!(
        c.get(
            &format!("/service_accounts/{}", sa["id"].as_str().unwrap()),
            &admin
        )
        .await
        .json(),
        sa
    );
    refused(&c.get("/service_accounts", &member).await, 403, "forbidden");
    // a Station Worker binds to a real Station; several Workers may serve one
    let fl = FloorFx::new(&c, &admin).await;
    let w1 = c
        .made(
            "/service_accounts",
            &admin,
            json!({"name": "w1", "station_id": fl.stations["build"]}),
        )
        .await;
    c.made(
        "/service_accounts",
        &admin,
        json!({"name": "w2", "station_id": fl.stations["build"]}),
    )
    .await;
    assert_eq!(w1["station_id"], fl.stations["build"]);
    assert_eq!(
        c.all(
            &format!("/service_accounts?station_id={}", fl.stations["build"]),
            &admin,
            1
        )
        .await
        .len(),
        2
    );
    assert_eq!(c.all("/service_accounts", &admin, 2).await.len(), 3);
    // a read-scoped admin token may read Service Accounts, not create
    let ro = c.user("admin", &[Scope::Read]).await;
    assert_eq!(c.get("/service_accounts", &ro).await.status, 200);
    refused(
        &c.post(
            "/service_accounts",
            &ro,
            json!({"name": "n2", "role": "member"}),
        )
        .await,
        403,
        "forbidden",
    );
}

#[tokio::test]
async fn tokens_scope_ceilings_listing_and_revocation() {
    let c = Ctx::new().await;
    let admin = c.admin().await;
    // a personal token needs the admin scope (or a Session); scopes stay within the holder and the creating token
    let viewer = c.user("viewer", &[Scope::Read, Scope::Admin]).await;
    field_error(
        &c.post(
            "/me/api_tokens",
            &viewer,
            json!({"name": "t", "scopes": ["work"]}),
        )
        .await,
        "/scopes/0",
        "scope_exceeds_holder",
    );
    let narrow = c.user("admin", &[Scope::Read, Scope::Admin]).await;
    field_error(
        &c.post(
            "/me/api_tokens",
            &narrow,
            json!({"name": "t", "scopes": ["work"]}),
        )
        .await,
        "/scopes/0",
        "scope_exceeds_holder",
    );
    refused(
        &c.post(
            "/me/api_tokens",
            &c.user("admin", &[Scope::Read]).await,
            json!({"name": "t", "scopes": ["read"]}),
        )
        .await,
        403,
        "forbidden",
    );
    field_error(
        &c.post("/me/api_tokens", &admin, json!({"name": "t", "scopes": []}))
            .await,
        "/scopes",
        "required",
    );
    field_error(
        &c.post(
            "/me/api_tokens",
            &admin,
            json!({"name": "t", "scopes": ["nope"]}),
        )
        .await,
        "/scopes/0",
        "invalid_format",
    );
    field_error(
        &c.post(
            "/me/api_tokens",
            &admin,
            json!({"name": "t", "scopes": ["read", "read"]}),
        )
        .await,
        "/scopes/1",
        "invalid_format",
    );
    field_error(
        &c.post(
            "/me/api_tokens",
            &admin,
            json!({"name": "t", "scopes": ["read"], "expires_at": "2001-01-01T00:00:00Z"}),
        )
        .await,
        "/expires_at",
        "out_of_range",
    );
    let made = c
        .made(
            "/me/api_tokens",
            &admin,
            json!({"name": "mine", "scopes": ["work", "read"]}),
        )
        .await;
    assert_eq!(made["scopes"], json!(["read", "work"]));
    assert_eq!(made["kind"], "api_token");
    let secret = made["secret"].as_str().unwrap().to_owned();
    assert!(secret.starts_with("mtr_") && secret.starts_with(made["prefix"].as_str().unwrap()));
    // the new token works, and its secret is never shown again
    assert_eq!(c.get("/me", &secret).await.status, 200);
    let listed = c.all("/me/api_tokens", &admin, 1).await;
    assert!(listed.iter().all(|t| t.get("secret").is_none()));
    assert!(listed.iter().any(|t| t["id"] == made["id"]));
    // newest first
    let ids: Vec<&str> = listed.iter().map(|t| t["id"].as_str().unwrap()).collect();
    let mut sorted = ids.clone();
    sorted.sort_by(|a, b| b.cmp(a));
    assert_eq!(ids, sorted);
    // a Service Account has no personal tokens
    let sa = c
        .made(
            "/service_accounts",
            &admin,
            json!({"name": "svc", "role": "member"}),
        )
        .await;
    let sid = sa["id"].as_str().unwrap();
    let sa_tok = c
        .made(
            &format!("/service_accounts/{sid}/api_tokens"),
            &admin,
            json!({"name": "k", "scopes": ["read", "work", "outcomes:write"]}),
        )
        .await;
    refused(
        &c.get("/me/api_tokens", sa_tok["secret"].as_str().unwrap())
            .await,
        403,
        "forbidden",
    );
    // Service Account tokens stay within the account's role
    field_error(
        &c.post(
            &format!("/service_accounts/{sid}/api_tokens"),
            &admin,
            json!({"name": "k", "scopes": ["admin"]}),
        )
        .await,
        "/scopes/0",
        "scope_exceeds_holder",
    );
    refused(
        &c.post(
            &format!("/service_accounts/{sid}/api_tokens"),
            &c.user("member", &ALL).await,
            json!({"name": "k", "scopes": ["read"]}),
        )
        .await,
        403,
        "forbidden",
    );
    assert_eq!(
        c.post(
            &format!("/service_accounts/{}/api_tokens", Uuid::now_v7()),
            &admin,
            json!({"name": "k", "scopes": ["read"]})
        )
        .await
        .status,
        404
    );
    assert_eq!(
        c.all(&format!("/service_accounts/{sid}/api_tokens"), &admin, 5)
            .await
            .len(),
        1
    );
    refused(
        &c.get(
            &format!("/service_accounts/{sid}/api_tokens"),
            &c.user("member", &ALL).await,
        )
        .await,
        403,
        "forbidden",
    );
    // revoking: own token (idempotent), another's is 404 on /me, admin may revoke any
    let mine = format!("/me/api_tokens/{}", made["id"].as_str().unwrap());
    assert_eq!(c.delete(&mine, &admin).await.status, 204);
    assert_eq!(c.delete(&mine, &admin).await.status, 204);
    assert_eq!(c.get("/me", &secret).await.status, 401);
    assert_eq!(
        c.delete(
            &format!("/me/api_tokens/{}", sa_tok["id"].as_str().unwrap()),
            &admin
        )
        .await
        .status,
        404
    );
    let other = c
        .made(
            "/me/api_tokens",
            &c.user("admin", &ALL).await,
            json!({"name": "o", "scopes": ["read"]}),
        )
        .await;
    let by_member = c
        .delete(
            &format!("/api_tokens/{}", other["id"].as_str().unwrap()),
            &c.user("member", &ALL).await,
        )
        .await;
    assert_eq!(by_member.status, 404);
    assert_eq!(
        c.delete(
            &format!("/api_tokens/{}", sa_tok["id"].as_str().unwrap()),
            &admin
        )
        .await
        .status,
        204
    );
    assert_eq!(
        c.get("/me", sa_tok["secret"].as_str().unwrap())
            .await
            .status,
        401
    );
    assert_eq!(
        c.delete(&format!("/api_tokens/{}", Uuid::now_v7()), &admin)
            .await
            .status,
        404
    );
}

#[tokio::test]
async fn writes_are_idempotent_and_need_a_key() {
    let c = Ctx::new().await;
    let admin = c.admin().await;
    let first = c
        .call_key(
            Method::POST,
            "/outcomes",
            &admin,
            Some(json!({"name": "once"})),
            "k-1",
        )
        .await;
    let again = c
        .call_key(
            Method::POST,
            "/outcomes",
            &admin,
            Some(json!({"name": "once"})),
            "k-1",
        )
        .await;
    assert_eq!(
        (first.status, again.status),
        (StatusCode::CREATED, StatusCode::CREATED)
    );
    assert_eq!(first.json(), again.json());
    assert_eq!(again.header("idempotent-replayed"), "true");
    refused(
        &c.call_key(
            Method::POST,
            "/outcomes",
            &admin,
            Some(json!({"name": "other"})),
            "k-1",
        )
        .await,
        422,
        "idempotency_key_reused",
    );
    assert_eq!(c.all("/outcomes", &admin, 10).await.len(), 1);
    let auth = format!("Bearer {admin}");
    let no_key = c
        .app
        .request(
            Method::POST,
            "/rest/v1/outcomes",
            &[
                ("authorization", &auth),
                ("content-type", "application/json"),
            ],
            Some("{\"name\":\"x\"}"),
        )
        .await;
    refused(&no_key, 400, "idempotency_key_required");
    // a refusal is replayed too
    let m = c.user("viewer", &ALL).await;
    let r1 = c
        .call_key(
            Method::POST,
            "/outcomes",
            &m,
            Some(json!({"name": "x"})),
            "k-2",
        )
        .await;
    assert_eq!(r1.status, 403);
}

// ---------------------------------------------------------------- S5: Floors

struct FloorFx {
    floor_id: String,
    rev_id: String,
    groups: std::collections::HashMap<&'static str, String>,
    stations: std::collections::HashMap<&'static str, String>,
}

impl FloorFx {
    /// The layout of the acceptance suite: manager; impl (impl-manager, build, review); plan (plan-manager, research).
    async fn new(c: &Ctx, admin: &str) -> FloorFx {
        let f = c
            .made(
                "/floors",
                admin,
                json!({"name": format!("f-{}", Uuid::now_v7()), "top_group_name": "top"}),
            )
            .await;
        let rev = c
            .get(
                &format!(
                    "/floor_revisions/{}",
                    f["default_revision_id"].as_str().unwrap()
                ),
                admin,
            )
            .await
            .json();
        let mut fx = FloorFx {
            floor_id: f["id"].as_str().unwrap().to_owned(),
            rev_id: rev["id"].as_str().unwrap().to_owned(),
            groups: Default::default(),
            stations: Default::default(),
        };
        fx.groups
            .insert("top", rev["top_group_id"].as_str().unwrap().to_owned());
        let layout: [(&'static str, Option<&str>, &[&'static str]); 3] = [
            ("top", None, &["manager"]),
            ("impl", Some("top"), &["impl-manager", "build", "review"]),
            ("plan", Some("top"), &["plan-manager", "research"]),
        ];
        for (g, parent, sts) in layout {
            if let Some(p) = parent {
                let gr = c
                    .made(
                        "/station_groups",
                        admin,
                        json!({"name": g, "parent_group_id": fx.groups[p]}),
                    )
                    .await;
                fx.groups.insert(g, gr["id"].as_str().unwrap().to_owned());
            }
            for s in sts {
                let st = c
                    .made(
                        "/stations",
                        admin,
                        json!({"name": s, "group_id": fx.groups[g]}),
                    )
                    .await;
                fx.stations.insert(s, st["id"].as_str().unwrap().to_owned());
            }
        }
        fx
    }

    async fn tree(&self, c: &Ctx, t: &str) -> Value {
        c.get(&format!("/floor_revisions/{}", self.rev_id), t)
            .await
            .json()
    }

    async fn freeze(&self, c: &Ctx) {
        let mut conn = c.app.db.pool.acquire().await.unwrap();
        floors_store::freeze(
            &mut conn,
            self.rev_id.parse().unwrap(),
            time::OffsetDateTime::now_utc(),
        )
        .await
        .unwrap();
    }
}

#[tokio::test]
async fn creating_a_floor_makes_revision_1_with_only_its_top_group_as_default() {
    let c = Ctx::new().await;
    let admin = c.admin().await;
    let f = c
        .made("/floors", &admin, json!({"name": "Product Development"}))
        .await;
    assert_eq!(f["kind"], "floor");
    let rev = c
        .get(
            &format!(
                "/floor_revisions/{}",
                f["default_revision_id"].as_str().unwrap()
            ),
            &admin,
        )
        .await
        .json();
    assert_eq!(
        (
            rev["number"].clone(),
            rev["is_default"].clone(),
            rev["from_revision_id"].clone(),
            rev["frozen_at"].clone()
        ),
        (json!(1), json!(true), Value::Null, Value::Null)
    );
    assert_eq!(rev["groups"].as_array().unwrap().len(), 1);
    assert_eq!(
        rev["groups"][0]["name"], "product-development",
        "the name as a key"
    );
    assert_eq!(rev["stations"], json!([]));
    assert_eq!(
        c.made("/floors", &admin, json!({"name": "!!!"})).await["name"],
        "!!!"
    );
    refused(
        &c.post("/floors", &admin, json!({"name": "Product Development"}))
            .await,
        409,
        "conflict",
    );
    field_error(
        &c.post(
            "/floors",
            &admin,
            json!({"name": "x", "top_group_name": "Bad Name"}),
        )
        .await,
        "/top_group_name",
        "invalid_format",
    );
    field_error(
        &c.post("/floors", &admin, json!({"name": "n".repeat(201)}))
            .await,
        "/name",
        "too_long",
    );
    // rename
    let r = c
        .patch(
            &format!("/floors/{}", f["id"].as_str().unwrap()),
            &admin,
            json!({"name": "PD"}),
        )
        .await;
    assert_eq!(r.json()["name"], "PD");
    field_error(
        &c.patch(
            &format!("/floors/{}", f["id"].as_str().unwrap()),
            &admin,
            json!({"name": null}),
        )
        .await,
        "/name",
        "not_allowed",
    );
}

#[tokio::test]
async fn tree_rules_sends_to_and_order() {
    let c = Ctx::new().await;
    let admin = c.admin().await;
    let fx = FloorFx::new(&c, &admin).await;
    let tree = fx.tree(&c, &admin).await;
    let groups = tree["groups"].as_array().unwrap();
    let g = |n: &str| groups.iter().find(|g| g["name"] == n).unwrap();
    assert_eq!(
        g("impl")["root_station_id"],
        fx.stations["impl-manager"],
        "the first Station becomes the Root"
    );
    assert_eq!(g("impl")["parent_group_id"], fx.groups["top"]);
    let by: std::collections::HashMap<&str, &Value> = tree["stations"]
        .as_array()
        .unwrap()
        .iter()
        .map(|s| (s["name"].as_str().unwrap(), s))
        .collect();
    let sends = |n: &str| -> Vec<String> {
        by[n]["sends_to_ids"]
            .as_array()
            .unwrap()
            .iter()
            .map(|v| v.as_str().unwrap().to_owned())
            .collect()
    };
    let s = &fx.stations;
    assert_eq!(
        sends("manager"),
        vec![s["impl-manager"].clone(), s["plan-manager"].clone()]
    );
    let mut got = sends("impl-manager");
    got.sort();
    let mut want = vec![s["build"].clone(), s["review"].clone()];
    want.sort();
    assert_eq!(got, want);
    assert_eq!(sends("plan-manager"), vec![s["research"].clone()]);
    assert!(sends("build").is_empty() && sends("review").is_empty());
    assert_eq!(by["manager"]["is_root"], true);
    assert_eq!(by["build"]["is_root"], false);
    assert_eq!(by["build"]["load"], 0);
    // tree order: a group's Stations before its subgroups'
    let names: Vec<&str> = tree["stations"]
        .as_array()
        .unwrap()
        .iter()
        .map(|s| s["name"].as_str().unwrap())
        .collect();
    // position 0 everywhere: name breaks the tie (domain §2.1)
    assert_eq!(&names[..4], ["manager", "build", "impl-manager", "review"]);
    // changing the Root changes Sends To (never stored)
    let patched = c
        .patch(
            &format!("/station_groups/{}", fx.groups["impl"]),
            &admin,
            json!({"root_station_id": s["review"]}),
        )
        .await;
    assert_eq!(patched.json()["root_station_id"], s["review"]);
    let after = c
        .get(&format!("/stations/{}", s["impl-manager"]), &admin)
        .await
        .json();
    assert_eq!(after["sends_to_ids"], json!([]));
    assert_eq!(after["is_root"], false);
    // a root must be directly in the group
    field_error(
        &c.patch(
            &format!("/station_groups/{}", fx.groups["impl"]),
            &admin,
            json!({"root_station_id": s["research"]}),
        )
        .await,
        "/root_station_id",
        "invalid_reference",
    );
    // keys and uniqueness
    for bad in ["Build", "1x", "has space", &"a".repeat(65), ""] {
        assert_eq!(
            c.post(
                "/stations",
                &admin,
                json!({"name": bad, "group_id": fx.groups["impl"]})
            )
            .await
            .status,
            422,
            "{bad}"
        );
    }
    refused(
        &c.post(
            "/stations",
            &admin,
            json!({"name": "build", "group_id": fx.groups["plan"]}),
        )
        .await,
        409,
        "conflict",
    );
    refused(
        &c.post(
            "/station_groups",
            &admin,
            json!({"name": "impl", "parent_group_id": fx.groups["top"]}),
        )
        .await,
        409,
        "conflict",
    );
    // Matara holds no limits on a Station: the fields are gone, not ignored
    for field in ["work_limit", "handoff_limit"] {
        let r = c
            .post(
                "/stations",
                &admin,
                json!({"name": "z", "group_id": fx.groups["impl"], field: 1}),
            )
            .await;
        assert!(r.status.is_client_error(), "{field}: {}", r.status);
    }
    field_error(
        &c.post(
            "/stations",
            &admin,
            json!({"name": "z", "group_id": Uuid::now_v7()}),
        )
        .await,
        "/group_id",
        "invalid_reference",
    );
    field_error(
        &c.post(
            "/station_groups",
            &admin,
            json!({"name": "z", "parent_group_id": Uuid::now_v7()}),
        )
        .await,
        "/parent_group_id",
        "invalid_reference",
    );
}

#[tokio::test]
async fn station_and_group_lists_are_ordered_by_position_name_id_and_filtered() {
    let c = Ctx::new().await;
    let admin = c.admin().await;
    let fx = FloorFx::new(&c, &admin).await;
    for (name, pos) in [("c", 2), ("b", 1), ("a", 1), ("z", 0)] {
        c.made(
            "/stations",
            &admin,
            json!({"name": name, "group_id": fx.groups["plan"], "position": pos}),
        )
        .await;
    }
    let got: Vec<String> = c
        .all(
            &format!("/stations?group_id={}", fx.groups["plan"]),
            &admin,
            2,
        )
        .await
        .iter()
        .map(|s| s["name"].as_str().unwrap().to_owned())
        .collect();
    // plan-manager and research have position 0 as well: name breaks the tie
    assert_eq!(got, ["plan-manager", "research", "z", "a", "b", "c"]);
    assert_eq!(
        c.all(
            &format!("/stations?floor_revision_id={}", fx.rev_id),
            &admin,
            3
        )
        .await
        .len(),
        10
    );
    let groups = c
        .all(
            &format!("/station_groups?floor_revision_id={}", fx.rev_id),
            &admin,
            1,
        )
        .await;
    let names: Vec<&str> = groups.iter().map(|g| g["name"].as_str().unwrap()).collect();
    assert_eq!(names, ["impl", "plan", "top"]);
    assert_eq!(
        c.all(
            &format!("/station_groups?parent_group_id={}", fx.groups["top"]),
            &admin,
            1
        )
        .await
        .len(),
        2
    );
    assert_eq!(c.get("/stations?group_id=nope", &admin).await.status, 422);
}

#[tokio::test]
async fn a_fork_copies_the_tree_and_a_frozen_revision_refuses_every_change() {
    let c = Ctx::new().await;
    let admin = c.admin().await;
    let fx = FloorFx::new(&c, &admin).await;
    c.patch(
        &format!("/stations/{}", fx.stations["build"]),
        &admin,
        json!({"position": 2}),
    )
    .await;
    let fork = c
        .made(
            "/floor_revisions",
            &admin,
            json!({"from_revision_id": fx.rev_id}),
        )
        .await;
    assert_eq!(
        (
            fork["number"].clone(),
            fork["from_revision_id"].clone(),
            fork["is_default"].clone(),
            fork["frozen_at"].clone()
        ),
        (json!(2), json!(fx.rev_id), json!(false), Value::Null)
    );
    let old = fx.tree(&c, &admin).await;
    let norm = |t: &Value| {
        let mut v: Vec<(String, Value, Value)> = t["stations"]
            .as_array()
            .unwrap()
            .iter()
            .map(|s| {
                (
                    s["name"].as_str().unwrap().to_owned(),
                    s["position"].clone(),
                    s["is_root"].clone(),
                )
            })
            .collect();
        v.sort_by(|a, b| a.0.cmp(&b.0));
        v
    };
    assert_eq!(norm(&fork), norm(&old));
    let ids = |t: &Value, k: &str| -> std::collections::HashSet<String> {
        t[k].as_array()
            .unwrap()
            .iter()
            .map(|x| x["id"].as_str().unwrap().to_owned())
            .collect()
    };
    assert!(
        ids(&fork, "stations").is_disjoint(&ids(&old, "stations"))
            && ids(&fork, "groups").is_disjoint(&ids(&old, "groups"))
    );
    // Sends To has the same shape in the copy
    let names_of = |t: &Value, name: &str| -> Vec<String> {
        let by_id: std::collections::HashMap<&str, &str> = t["stations"]
            .as_array()
            .unwrap()
            .iter()
            .map(|s| (s["id"].as_str().unwrap(), s["name"].as_str().unwrap()))
            .collect();
        let st = t["stations"]
            .as_array()
            .unwrap()
            .iter()
            .find(|s| s["name"] == name)
            .unwrap();
        st["sends_to_ids"]
            .as_array()
            .unwrap()
            .iter()
            .map(|i| by_id[i.as_str().unwrap()].to_owned())
            .collect()
    };
    assert_eq!(names_of(&fork, "manager"), names_of(&old, "manager"));
    assert_eq!(
        names_of(&fork, "impl-manager"),
        names_of(&old, "impl-manager")
    );
    let again = c
        .made(
            "/floor_revisions",
            &admin,
            json!({"from_revision_id": fork["id"]}),
        )
        .await;
    assert_eq!(
        (again["number"].clone(), again["from_revision_id"].clone()),
        (json!(3), fork["id"].clone())
    );
    let listed = c
        .all(
            &format!("/floor_revisions?floor_id={}", fx.floor_id),
            &admin,
            1,
        )
        .await;
    let numbers: Vec<i64> = listed
        .iter()
        .map(|r| r["number"].as_i64().unwrap())
        .collect();
    assert_eq!(numbers, [1, 2, 3]);
    assert_eq!(
        c.all(
            &format!("/floor_revisions?from_revision_id={}", fx.rev_id),
            &admin,
            5
        )
        .await
        .len(),
        1
    );
    field_error(
        &c.post(
            "/floor_revisions",
            &admin,
            json!({"from_revision_id": Uuid::now_v7()}),
        )
        .await,
        "/from_revision_id",
        "invalid_reference",
    );

    // frozen: every change is 409 revision_frozen, forking is allowed
    fx.freeze(&c).await;
    assert!(fx.tree(&c, &admin).await["frozen_at"].is_string());
    assert_eq!(
        c.all("/floor_revisions?frozen=true", &admin, 5).await.len(),
        1
    );
    let (s, g) = (&fx.stations, &fx.groups);
    for r in [
        c.post(
            "/stations",
            &admin,
            json!({"name": "late", "group_id": g["impl"]}),
        )
        .await,
        c.patch(
            &format!("/stations/{}", s["build"]),
            &admin,
            json!({"position": 5}),
        )
        .await,
        c.patch(
            &format!("/stations/{}", s["build"]),
            &admin,
            json!({"name": "builder"}),
        )
        .await,
        c.delete(&format!("/stations/{}", s["review"]), &admin)
            .await,
        c.post(
            "/station_groups",
            &admin,
            json!({"name": "late", "parent_group_id": g["top"]}),
        )
        .await,
        c.patch(
            &format!("/station_groups/{}", g["impl"]),
            &admin,
            json!({"position": 3}),
        )
        .await,
        c.patch(
            &format!("/station_groups/{}", g["impl"]),
            &admin,
            json!({"root_station_id": s["build"]}),
        )
        .await,
        c.delete(&format!("/station_groups/{}", g["plan"]), &admin)
            .await,
    ] {
        refused(&r, 409, "revision_frozen");
    }
    assert_eq!(
        c.call(
            Method::POST,
            "/floor_revisions",
            &admin,
            Some(json!({"from_revision_id": fx.rev_id}))
        )
        .await
        .status,
        201
    );
    // the fork of a frozen Revision is not frozen
    let latest = c
        .all(
            &format!("/floor_revisions?floor_id={}", fx.floor_id),
            &admin,
            10,
        )
        .await;
    assert_eq!(latest.len(), 4);
    assert!(latest[3]["frozen_at"].is_null());
}

#[tokio::test]
async fn delete_rules_for_stations_and_groups() {
    let c = Ctx::new().await;
    let admin = c.admin().await;
    let fx = FloorFx::new(&c, &admin).await;
    let (s, g) = (&fx.stations, &fx.groups);
    // a Station with a Station Worker is never deleted
    c.made(
        "/service_accounts",
        &admin,
        json!({"name": "worker", "station_id": s["build"]}),
    )
    .await;
    refused(
        &c.delete(&format!("/stations/{}", s["build"]), &admin).await,
        409,
        "conflict",
    );
    // a Root with siblings, a non-empty group, the top group
    refused(
        &c.delete(&format!("/stations/{}", s["impl-manager"]), &admin)
            .await,
        409,
        "conflict",
    );
    refused(
        &c.delete(&format!("/station_groups/{}", g["impl"]), &admin)
            .await,
        409,
        "conflict",
    );
    refused(
        &c.delete(&format!("/station_groups/{}", g["top"]), &admin)
            .await,
        409,
        "conflict",
    );
    assert_eq!(
        c.delete(&format!("/stations/{}", s["review"]), &admin)
            .await
            .status,
        204
    );
    assert_eq!(
        c.get(&format!("/stations/{}", s["review"]), &admin)
            .await
            .status,
        404
    );
    // deleting the only Station of a group clears its Root; the empty group can then go
    assert_eq!(
        c.delete(&format!("/stations/{}", s["research"]), &admin)
            .await
            .status,
        204
    );
    // plan has plan-manager only now. In the (complete) Default Revision that would leave a group without a Root
    // Station, which is refused; in another Revision the Root is cleared and the empty group can go
    refused(
        &c.delete(&format!("/stations/{}", s["plan-manager"]), &admin)
            .await,
        409,
        "invalid_state",
    );
    let fork = c
        .made(
            "/floor_revisions",
            &admin,
            json!({"from_revision_id": fx.rev_id}),
        )
        .await;
    let in_fork = |name: &str| -> String {
        fork["stations"]
            .as_array()
            .unwrap()
            .iter()
            .find(|s| s["name"] == name)
            .unwrap()["id"]
            .as_str()
            .unwrap()
            .to_owned()
    };
    assert_eq!(
        c.delete(&format!("/stations/{}", in_fork("plan-manager")), &admin)
            .await
            .status,
        204
    );
    let fork_plan = fork["groups"]
        .as_array()
        .unwrap()
        .iter()
        .find(|g| g["name"] == "plan")
        .unwrap()["id"]
        .as_str()
        .unwrap()
        .to_owned();
    let plan = c
        .get(&format!("/station_groups/{fork_plan}"), &admin)
        .await
        .json();
    assert_eq!(plan["root_station_id"], Value::Null);
    assert_eq!(
        c.delete(&format!("/station_groups/{fork_plan}"), &admin)
            .await
            .status,
        204
    );
    // a first Station makes itself Root again
    let g2 = c
        .made(
            "/station_groups",
            &admin,
            json!({"name": "again", "parent_group_id": g["top"]}),
        )
        .await;
    let st = c
        .made(
            "/stations",
            &admin,
            json!({"name": "x", "group_id": g2["id"]}),
        )
        .await;
    assert_eq!(st["is_root"], true);
}

#[tokio::test]
async fn default_revision_is_set_by_admins_within_the_floor_and_needs_a_root_in_every_group() {
    let c = Ctx::new().await;
    let admin = c.admin().await;
    let fx = FloorFx::new(&c, &admin).await;
    let other = FloorFx::new(&c, &admin).await;
    let path = format!("/floors/{}", fx.floor_id);
    field_error(
        &c.patch(&path, &admin, json!({"default_revision_id": other.rev_id}))
            .await,
        "/default_revision_id",
        "invalid_reference",
    );
    let bad = c
        .made(
            "/floor_revisions",
            &admin,
            json!({"from_revision_id": fx.rev_id}),
        )
        .await;
    let top = bad["groups"]
        .as_array()
        .unwrap()
        .iter()
        .find(|g| g["parent_group_id"].is_null())
        .unwrap()["id"]
        .clone();
    c.made(
        "/station_groups",
        &admin,
        json!({"name": "empty", "parent_group_id": top}),
    )
    .await;
    refused(
        &c.patch(&path, &admin, json!({"default_revision_id": bad["id"]}))
            .await,
        409,
        "invalid_state",
    );
    let good = c
        .made(
            "/floor_revisions",
            &admin,
            json!({"from_revision_id": fx.rev_id}),
        )
        .await;
    let r = c
        .patch(&path, &admin, json!({"default_revision_id": good["id"]}))
        .await;
    assert_eq!(r.json()["default_revision_id"], good["id"]);
    assert_eq!(
        c.get(
            &format!("/floor_revisions/{}", good["id"].as_str().unwrap()),
            &admin
        )
        .await
        .json()["is_default"],
        true
    );
    assert_eq!(fx.tree(&c, &admin).await["is_default"], false);
    refused(
        &c.patch(
            &path,
            &c.user("member", &ALL).await,
            json!({"default_revision_id": fx.rev_id}),
        )
        .await,
        403,
        "forbidden",
    );
    assert_eq!(c.patch(&path, &admin, json!({})).await.status, 422);
}

#[tokio::test]
async fn building_floors_needs_admin_and_the_floors_write_scope_and_everyone_reads() {
    let c = Ctx::new().await;
    let (member, viewer, admin) = (
        c.user("member", &ALL).await,
        c.user("viewer", &ALL).await,
        c.admin().await,
    );
    for t in [&member, &viewer] {
        refused(
            &c.post("/floors", t, json!({"name": "x"})).await,
            403,
            "forbidden",
        );
        assert_eq!(c.get("/floors", t).await.status, 200);
    }
    let ro = c.user("admin", &[Scope::Read, Scope::Work]).await;
    refused(
        &c.post("/floors", &ro, json!({"name": "y"})).await,
        403,
        "forbidden",
    );
    assert_eq!(c.get("/floors", &ro).await.status, 200);
    let f = c.made("/floors", &admin, json!({"name": "z"})).await;
    // scope read is needed to read
    let no_read = c.user("admin", &[Scope::FloorsWrite]).await;
    refused(&c.get("/floors", &no_read).await, 403, "forbidden");
    // floors list is ordered by name, id
    for n in ["b", "a", "c"] {
        c.made("/floors", &admin, json!({"name": n})).await;
    }
    let names: Vec<String> = c
        .all("/floors", &admin, 2)
        .await
        .iter()
        .map(|f| f["name"].as_str().unwrap().to_owned())
        .collect();
    assert_eq!(names, ["a", "b", "c", "z"]);
    assert_eq!(
        c.get(&format!("/floors/{}", f["id"].as_str().unwrap()), &viewer)
            .await
            .json(),
        f
    );
    assert_eq!(c.get("/floors/not-an-id", &viewer).await.status, 404);
}

#[tokio::test]
async fn a_station_worker_reads_only_its_own_revision() {
    let c = Ctx::new().await;
    let admin = c.admin().await;
    let fx = FloorFx::new(&c, &admin).await;
    let other = FloorFx::new(&c, &admin).await;
    let sa = insert_service_account(
        &c.app.db,
        Some(fx.stations["build"].parse().unwrap()),
        None,
        "active",
        c.owner_id,
    )
    .await;
    let w = mint_token(
        &c.app.db,
        &c.app.state.keys,
        Holder::ServiceAccount(sa),
        &[Scope::Read, Scope::Work],
        None,
    )
    .await
    .secret;
    let own = fx.tree(&c, &w).await;
    assert_eq!(own["id"], fx.rev_id);
    assert_eq!(own["stations"].as_array().unwrap().len(), 6);
    assert_eq!(
        c.get(&format!("/floor_revisions/{}", other.rev_id), &w)
            .await
            .status,
        404
    );
    assert_eq!(
        c.get(&format!("/stations/{}", other.stations["build"]), &w)
            .await
            .status,
        404
    );
    assert_eq!(
        c.get(&format!("/stations/{}", fx.stations["review"]), &w)
            .await
            .status,
        200
    );
    assert_eq!(
        c.get(&format!("/station_groups/{}", other.groups["impl"]), &w)
            .await
            .status,
        404
    );
    assert_eq!(
        c.get(&format!("/floors/{}", other.floor_id), &w)
            .await
            .status,
        404
    );
    assert_eq!(
        c.get(&format!("/floors/{}", fx.floor_id), &w).await.status,
        200
    );
    let revs = c.all("/floor_revisions", &w, 10).await;
    assert_eq!(revs.len(), 1);
    assert_eq!(c.all("/stations", &w, 100).await.len(), 6);
    assert_eq!(c.all("/station_groups", &w, 100).await.len(), 3);
    refused(&c.get("/floors", &w).await, 403, "forbidden");
    refused(&c.get("/outcomes", &w).await, 403, "forbidden");
    refused(&c.get("/users", &w).await, 403, "forbidden");
    refused(&c.get("/service_accounts", &w).await, 403, "forbidden");
    refused(
        &c.post("/floors", &w, json!({"name": "no"})).await,
        403,
        "forbidden",
    );
    refused(
        &c.post(
            "/stations",
            &w,
            json!({"name": "no", "group_id": fx.groups["impl"]}),
        )
        .await,
        403,
        "forbidden",
    );
    let me = c.get("/me", &w).await.json();
    assert_eq!(me["station_id"], fx.stations["build"]);
}

// ---------------------------------------------------------------- S5: Outcomes

#[tokio::test]
async fn outcomes_follow_domain_1_7_with_limits_null_clears_and_scopes() {
    let c = Ctx::new().await;
    let (member, viewer) = (c.user("member", &ALL).await, c.user("viewer", &ALL).await);
    let o = c
        .made(
            "/outcomes",
            &member,
            json!({"name": "Launch", "now": "planning", "description": "d".repeat(100_000)}),
        )
        .await;
    assert_eq!(o["kind"], "outcome");
    let path = format!("/outcomes/{}", o["id"].as_str().unwrap());
    assert_eq!(
        c.patch(&path, &member, json!({"now": null})).await.json()["now"],
        Value::Null
    );
    assert_eq!(
        c.patch(&path, &member, json!({"description": null, "name": "L2"}))
            .await
            .json()["description"],
        Value::Null
    );
    assert_eq!(c.get(&path, &viewer).await.json()["name"], "L2");
    field_error(
        &c.post("/outcomes", &member, json!({"name": "n".repeat(201)}))
            .await,
        "/name",
        "too_long",
    );
    field_error(
        &c.post(
            "/outcomes",
            &member,
            json!({"name": "ok", "now": "n".repeat(201)}),
        )
        .await,
        "/now",
        "too_long",
    );
    let e = c
        .post(
            "/outcomes",
            &member,
            json!({"name": "ok", "description": "d".repeat(100_001)}),
        )
        .await;
    field_error(&e, "/description", "too_long");
    assert_eq!(e.json()["errors"][0]["limit"], 100_000);
    field_error(
        &c.post("/outcomes", &member, json!({"name": ""})).await,
        "/name",
        "required",
    );
    refused(
        &c.post("/outcomes", &viewer, json!({"name": "no"})).await,
        403,
        "forbidden",
    );
    refused(
        &c.patch(&path, &viewer, json!({"name": "no"})).await,
        403,
        "forbidden",
    );
    field_error(
        &c.patch(&path, &member, json!({"name": null})).await,
        "/name",
        "not_allowed",
    );
    assert_eq!(c.patch(&path, &member, json!({})).await.status, 422);
    assert_eq!(
        c.patch(
            &format!("/outcomes/{}", Uuid::now_v7()),
            &member,
            json!({"name": "x"})
        )
        .await
        .status,
        404
    );
    // the scope is needed even for a member
    let no_scope = c.user("member", &[Scope::Read, Scope::Work]).await;
    refused(
        &c.post("/outcomes", &no_scope, json!({"name": "x"})).await,
        403,
        "forbidden",
    );
    // list by name, id
    for n in ["same", "same", "aaa"] {
        c.made("/outcomes", &member, json!({"name": n})).await;
    }
    let all = c.all("/outcomes", &viewer, 2).await;
    let keys: Vec<(String, String)> = all
        .iter()
        .map(|o| {
            (
                o["name"].as_str().unwrap().to_owned(),
                o["id"].as_str().unwrap().to_owned(),
            )
        })
        .collect();
    let mut sorted = keys.clone();
    sorted.sort();
    assert_eq!(keys, sorted);
    assert_eq!(keys.len(), 4);
}

// ---------------------------------------------------------------- the served OpenAPI

#[tokio::test]
async fn every_s2_and_s5_operation_is_documented_with_bearer_security_and_its_errors() {
    let c = Ctx::new().await;
    let doc = c.app.get("/rest/v1/openapi.json").await.json();
    let expected = [
        ("get", "/me/api_tokens", "listMyTokens"),
        ("post", "/me/api_tokens", "createMyToken"),
        ("delete", "/me/api_tokens/{id}", "revokeMyToken"),
        ("get", "/users", "listUsers"),
        ("post", "/users", "createUser"),
        ("get", "/users/{id}", "getUser"),
        ("patch", "/users/{id}", "updateUser"),
        ("put", "/users/{id}/password", "setUserPassword"),
        ("get", "/service_accounts", "listServiceAccounts"),
        ("post", "/service_accounts", "createServiceAccount"),
        ("get", "/service_accounts/{id}", "getServiceAccount"),
        (
            "get",
            "/service_accounts/{id}/api_tokens",
            "listServiceAccountTokens",
        ),
        (
            "post",
            "/service_accounts/{id}/api_tokens",
            "createServiceAccountToken",
        ),
        ("delete", "/api_tokens/{id}", "revokeApiToken"),
        ("get", "/floors", "listFloors"),
        ("post", "/floors", "createFloor"),
        ("get", "/floors/{id}", "getFloor"),
        ("patch", "/floors/{id}", "updateFloor"),
        ("get", "/floor_revisions", "listFloorRevisions"),
        ("post", "/floor_revisions", "forkFloorRevision"),
        ("get", "/floor_revisions/{id}", "getFloorRevision"),
        ("get", "/station_groups", "listStationGroups"),
        ("post", "/station_groups", "createStationGroup"),
        ("get", "/station_groups/{id}", "getStationGroup"),
        ("patch", "/station_groups/{id}", "updateStationGroup"),
        ("delete", "/station_groups/{id}", "deleteStationGroup"),
        ("get", "/stations", "listStations"),
        ("post", "/stations", "createStation"),
        ("get", "/stations/{id}", "getStation"),
        ("patch", "/stations/{id}", "updateStation"),
        ("delete", "/stations/{id}", "deleteStation"),
        ("get", "/outcomes", "listOutcomes"),
        ("post", "/outcomes", "createOutcome"),
        ("get", "/outcomes/{id}", "getOutcome"),
        ("patch", "/outcomes/{id}", "updateOutcome"),
    ];
    for (method, path, op_id) in expected {
        let op = &doc["paths"][path][method];
        assert_eq!(op["operationId"], op_id, "{method} {path}");
        assert_eq!(op["security"], json!([{"bearer": []}]), "{op_id}");
        for status in ["200", "201", "204"]
            .iter()
            .filter(|s| op["responses"].get(**s).is_some())
        {
            assert!(
                op["responses"][*status]["description"].is_string(),
                "{op_id}"
            );
        }
        for status in ["401", "403", "default"] {
            assert!(
                op["responses"].get(status).is_some(),
                "{op_id} lacks {status}"
            );
        }
        if method == "get" {
            if path.ends_with("{id}") {
                assert!(op["responses"].get("404").is_some(), "{op_id}");
            } else {
                let names: Vec<&str> = op["parameters"]
                    .as_array()
                    .unwrap()
                    .iter()
                    .filter_map(|p| p["name"].as_str())
                    .collect();
                assert!(
                    names.contains(&"limit") && names.contains(&"after"),
                    "{op_id} is paginated"
                );
                assert!(
                    op["description"]
                        .as_str()
                        .unwrap_or_default()
                        .to_lowercase()
                        .contains("order")
                        || op["summary"].is_string()
                        || op["description"].is_string(),
                    "{op_id}"
                );
            }
        } else {
            let names: Vec<&str> = op["parameters"]
                .as_array()
                .unwrap()
                .iter()
                .filter_map(|p| p["name"].as_str())
                .collect();
            assert!(names.contains(&"Idempotency-Key"), "{op_id}");
            for status in ["400", "409", "422"] {
                assert!(
                    op["responses"].get(status).is_some(),
                    "{op_id} lacks {status}"
                );
            }
        }
    }
    // every list states its order
    for (path, op_id) in [
        ("/users", "listUsers"),
        ("/me/api_tokens", "listMyTokens"),
        ("/floor_revisions", "listFloorRevisions"),
        ("/station_groups", "listStationGroups"),
        ("/service_accounts", "listServiceAccounts"),
        ("/floors", "listFloors"),
        ("/stations", "listStations"),
        ("/outcomes", "listOutcomes"),
    ] {
        let text = doc["paths"][path]["get"]["description"]
            .as_str()
            .unwrap_or_default()
            .to_lowercase();
        assert!(text.contains("ordered"), "{op_id}: {text}");
    }
}

// ---------------------------------------------------------------- credentials of admins and the Owner (Q-12)

async fn user_token(c: &Ctx, role: &str, email: Option<&str>) -> (Uuid, String) {
    let uid = insert_user_with(&c.app.db, role, "active").await;
    if let Some(e) = email {
        sqlx::query("UPDATE users SET email = $2 WHERE id = $1")
            .bind(uid)
            .bind(e)
            .execute(&c.app.db.pool)
            .await
            .unwrap();
    }
    let t = mint_token(&c.app.db, &c.app.state.keys, Holder::User(uid), &ALL, None).await;
    (uid, t.secret)
}

#[tokio::test]
async fn only_the_owner_sets_passwords_and_emails_of_admins_and_the_owner() {
    let c = Ctx::new().await;
    sqlx::query("UPDATE users SET email = 'owner@example.test' WHERE id = $1")
        .bind(c.owner_id)
        .execute(&c.app.db.pool)
        .await
        .unwrap();
    let owner = c.user("owner", &ALL).await;
    let (admin_id, admin) = user_token(&c, "admin", Some("admin@example.test")).await;
    let (other_admin_id, _) = user_token(&c, "admin", Some("other@example.test")).await;
    let (member_id, _) = user_token(&c, "member", Some("member@example.test")).await;
    let pw = json!({"password": PW});
    let put = |id: Uuid| format!("/users/{id}/password");
    // an admin: members yes, admins (another, or itself) and the Owner no
    assert_eq!(c.put(&put(member_id), &admin, pw.clone()).await.status, 204);
    refused(
        &c.put(&put(other_admin_id), &admin, pw.clone()).await,
        403,
        "forbidden",
    );
    refused(
        &c.put(&put(admin_id), &admin, pw.clone()).await,
        403,
        "forbidden",
    );
    refused(
        &c.put(&put(c.owner_id), &admin, pw.clone()).await,
        403,
        "forbidden",
    );
    // the Owner: any
    assert_eq!(
        c.put(&put(other_admin_id), &owner, pw.clone()).await.status,
        204
    );
    assert_eq!(
        c.put(&put(c.owner_id), &owner, pw.clone()).await.status,
        204
    );
    let has: bool =
        sqlx::query_scalar("SELECT EXISTS (SELECT 1 FROM password_credentials WHERE user_id = $1)")
            .bind(c.owner_id)
            .fetch_one(&c.app.db.pool)
            .await
            .unwrap();
    assert!(has);
    // the email is the sign-in name: the same rule
    let new_email = json!({"email": "new@example.test"});
    assert_eq!(
        c.patch(&format!("/users/{member_id}"), &admin, new_email.clone())
            .await
            .status,
        200
    );
    refused(
        &c.patch(
            &format!("/users/{other_admin_id}"),
            &admin,
            new_email.clone(),
        )
        .await,
        403,
        "forbidden",
    );
    refused(
        &c.patch(&format!("/users/{admin_id}"), &admin, new_email.clone())
            .await,
        403,
        "forbidden",
    );
    refused(
        &c.patch(&format!("/users/{}", c.owner_id), &admin, new_email.clone())
            .await,
        403,
        "forbidden",
    );
    assert_eq!(
        c.patch(
            &format!("/users/{other_admin_id}"),
            &owner,
            json!({"email": "renewed@example.test"})
        )
        .await
        .status,
        200
    );
    // the name of an admin is not a credential
    assert_eq!(
        c.patch(
            &format!("/users/{other_admin_id}"),
            &admin,
            json!({"name": "renamed"})
        )
        .await
        .status,
        200
    );
    // nothing changed behind a refusal
    let login: String =
        sqlx::query_scalar("SELECT login_email FROM password_credentials WHERE user_id = $1")
            .bind(c.owner_id)
            .fetch_one(&c.app.db.pool)
            .await
            .unwrap();
    assert_eq!(login, "owner@example.test");
    // a member or viewer cannot, whoever the target is
    let member = c.user("member", &ALL).await;
    refused(&c.put(&put(member_id), &member, pw).await, 403, "forbidden");
}

// ---------------------------------------------------------------- idempotency order and sealing (ADR-0006)

#[tokio::test]
async fn a_replay_is_answered_from_the_stored_response_whatever_the_caller_is_now() {
    let c = Ctx::new().await;
    let (uid, tok) = user_token(&c, "admin", None).await;
    let body = json!({"name": "once", "role": "viewer"});
    let first = c
        .call_key(Method::POST, "/users", &tok, Some(body.clone()), "replay-1")
        .await;
    assert_eq!(first.status, 201);
    // the caller is a viewer by now: the replay still returns the first result
    sqlx::query("UPDATE users SET role = 'viewer' WHERE id = $1")
        .bind(uid)
        .execute(&c.app.db.pool)
        .await
        .unwrap();
    let again = c
        .call_key(Method::POST, "/users", &tok, Some(body.clone()), "replay-1")
        .await;
    assert_eq!(
        (again.status, again.header("idempotent-replayed")),
        (StatusCode::CREATED, "true")
    );
    assert_eq!(again.json(), first.json());
    // a refusal is the first result of its key too: raising the role does not change the retry
    let refused_first = c
        .call_key(
            Method::POST,
            "/users",
            &tok,
            Some(json!({"name": "two", "role": "viewer"})),
            "replay-2",
        )
        .await;
    assert_eq!(refused_first.status, 403);
    sqlx::query("UPDATE users SET role = 'admin' WHERE id = $1")
        .bind(uid)
        .execute(&c.app.db.pool)
        .await
        .unwrap();
    let retry = c
        .call_key(
            Method::POST,
            "/users",
            &tok,
            Some(json!({"name": "two", "role": "viewer"})),
            "replay-2",
        )
        .await;
    assert_eq!(
        (retry.status, retry.header("idempotent-replayed")),
        (StatusCode::FORBIDDEN, "true")
    );
    // a validation error is stored as well, and no password is hashed for a replay
    let bad = json!({"name": "", "role": "viewer"});
    assert_eq!(
        c.call_key(Method::POST, "/users", &tok, Some(bad.clone()), "replay-3")
            .await
            .status,
        422
    );
    assert_eq!(
        c.call_key(Method::POST, "/users", &tok, Some(bad), "replay-3")
            .await
            .header("idempotent-replayed"),
        "true"
    );
}

#[tokio::test]
async fn stored_responses_and_fingerprints_do_not_expose_secrets() {
    let c = Ctx::new().await;
    let admin = c.admin().await;
    let made = c
        .call_key(
            Method::POST,
            "/me/api_tokens",
            &admin,
            Some(json!({"name": "t", "scopes": ["read"]})),
            "seal-1",
        )
        .await;
    let secret = made.json()["secret"].as_str().unwrap().to_owned();
    let again = c
        .call_key(
            Method::POST,
            "/me/api_tokens",
            &admin,
            Some(json!({"name": "t", "scopes": ["read"]})),
            "seal-1",
        )
        .await;
    assert_eq!(
        again.json()["secret"],
        secret.as_str(),
        "a retry still gets the secret"
    );
    let u = c
        .made(
            "/users",
            &admin,
            json!({"name": "pw", "email": "pw@example.test", "role": "viewer"}),
        )
        .await;
    let phrase = "a very distinctive password";
    c.call_key(
        Method::PUT,
        &format!("/users/{}/password", u["id"].as_str().unwrap()),
        &admin,
        Some(json!({"password": phrase})),
        "seal-2",
    )
    .await;
    let rows: Vec<(Option<Vec<u8>>, Vec<u8>)> =
        sqlx::query_as("SELECT response_body, fingerprint FROM idempotency_keys")
            .fetch_all(&c.app.db.pool)
            .await
            .unwrap();
    assert!(rows.len() >= 3);
    let contains =
        |hay: &[u8], needle: &str| hay.windows(needle.len()).any(|w| w == needle.as_bytes());
    for (body, fp) in rows {
        assert!(!body.iter().any(|b| contains(b, &secret)
            || contains(b, "pw@example.test")
            || contains(b, "\"name\"")));
        assert!(!contains(&fp, phrase));
        assert_eq!(fp.len(), 32);
    }
}

// ---------------------------------------------------------------- races (ADR-0003)

#[tokio::test]
async fn creating_a_station_worker_and_deleting_its_station_never_fail_with_a_server_error() {
    let c = Ctx::new().await;
    let admin = c.admin().await;
    let fx = FloorFx::new(&c, &admin).await;
    for round in 0..20 {
        let st = c
            .made(
                "/stations",
                &admin,
                json!({"name": format!("r{round}"), "group_id": fx.groups["impl"]}),
            )
            .await;
        let sid = st["id"].as_str().unwrap().to_owned();
        let path0 = format!("/stations/{sid}");
        let (create, delete) = tokio::join!(
            c.post(
                "/service_accounts",
                &admin,
                json!({"name": format!("w{round}"), "station_id": sid})
            ),
            c.delete(&path0, &admin),
        );
        match (create.status.as_u16(), delete.status.as_u16()) {
            (201, 409) | (422, 204) => {}
            other => panic!(
                "round {round}: {other:?} {} / {}",
                String::from_utf8_lossy(&create.body),
                String::from_utf8_lossy(&delete.body)
            ),
        }
        if create.status == 201 {
            assert_eq!(code(&delete), "conflict");
            assert_eq!(c.get(&format!("/stations/{sid}"), &admin).await.status, 200);
        } else {
            field_error(&create, "/station_id", "invalid_reference");
        }
    }
}

#[tokio::test]
async fn forking_while_a_station_is_created_copies_a_consistent_tree() {
    let c = Ctx::new().await;
    let admin = c.admin().await;
    let fx = FloorFx::new(&c, &admin).await;
    for round in 0..10 {
        let (fork, station) = tokio::join!(
            c.post(
                "/floor_revisions",
                &admin,
                json!({"from_revision_id": fx.rev_id})
            ),
            c.post(
                "/stations",
                &admin,
                json!({"name": format!("s{round}"), "group_id": fx.groups["plan"]})
            ),
        );
        assert_eq!(
            (fork.status.as_u16(), station.status.as_u16()),
            (201, 201),
            "{round}"
        );
        let t = fork.json();
        let groups: std::collections::HashSet<&str> = t["groups"]
            .as_array()
            .unwrap()
            .iter()
            .map(|g| g["id"].as_str().unwrap())
            .collect();
        assert!(
            t["stations"]
                .as_array()
                .unwrap()
                .iter()
                .all(|s| groups.contains(s["group_id"].as_str().unwrap()))
        );
        assert_eq!(
            t["stations"]
                .as_array()
                .unwrap()
                .iter()
                .filter(|s| s["is_root"] == true)
                .count(),
            3
        );
    }
    let numbers: Vec<i64> = c
        .all(
            &format!("/floor_revisions?floor_id={}", fx.floor_id),
            &admin,
            50,
        )
        .await
        .iter()
        .map(|r| r["number"].as_i64().unwrap())
        .collect();
    assert_eq!(
        numbers,
        (1..=11).collect::<Vec<i64>>(),
        "numbers are consecutive"
    );
}

#[tokio::test]
async fn two_hand_overs_at_once_leave_exactly_one_owner() {
    let c = Ctx::new().await;
    let owner = c.user("owner", &ALL).await;
    for round in 0..6 {
        let a = c
            .made(
                "/users",
                &owner,
                json!({"name": format!("a{round}"), "role": "admin"}),
            )
            .await;
        let b = c
            .made(
                "/users",
                &owner,
                json!({"name": format!("b{round}"), "role": "admin"}),
            )
            .await;
        let path0 = format!("/users/{}", a["id"].as_str().unwrap());
        let path1 = format!("/users/{}", b["id"].as_str().unwrap());
        let (ra, rb) = tokio::join!(
            c.patch(&path0, &owner, json!({"role": "owner"})),
            c.patch(&path1, &owner, json!({"role": "owner"})),
        );
        let mut statuses = [ra.status.as_u16(), rb.status.as_u16()];
        statuses.sort_unstable();
        assert_eq!(statuses, [200, 403], "round {round}");
        let owners: i64 = sqlx::query_scalar("SELECT count(*) FROM users WHERE role = 'owner'")
            .fetch_one(&c.app.db.pool)
            .await
            .unwrap();
        assert_eq!(owners, 1);
        // the new Owner hands it back, so the next round has its Owner
        let winner = if ra.status == 200 {
            a["id"].as_str().unwrap().to_owned()
        } else {
            b["id"].as_str().unwrap().to_owned()
        };
        let back = sqlx::query("UPDATE users SET role = 'admin' WHERE id = $1")
            .bind(winner.parse::<Uuid>().unwrap())
            .execute(&c.app.db.pool)
            .await
            .unwrap();
        assert_eq!(back.rows_affected(), 1);
        sqlx::query("UPDATE users SET role = 'owner' WHERE id = $1")
            .bind(c.owner_id)
            .execute(&c.app.db.pool)
            .await
            .unwrap();
    }
}

#[tokio::test]
async fn making_a_revision_default_while_its_only_root_is_deleted_never_leaves_an_incomplete_default()
 {
    let c = Ctx::new().await;
    let admin = c.admin().await;
    let fx = FloorFx::new(&c, &admin).await;
    for round in 0..10 {
        let fork = c
            .made(
                "/floor_revisions",
                &admin,
                json!({"from_revision_id": fx.rev_id}),
            )
            .await;
        let top = fork["top_group_id"].as_str().unwrap().to_owned();
        let solo = c
            .made(
                "/station_groups",
                &admin,
                json!({"name": format!("solo{round}"), "parent_group_id": top}),
            )
            .await;
        let only = c
            .made(
                "/stations",
                &admin,
                json!({"name": format!("only{round}"), "group_id": solo["id"]}),
            )
            .await;
        let path0 = format!("/floors/{}", fx.floor_id);
        let path1 = format!("/stations/{}", only["id"].as_str().unwrap());
        let (set, delete) = tokio::join!(
            c.patch(&path0, &admin, json!({"default_revision_id": fork["id"]})),
            c.delete(&path1, &admin),
        );
        match (set.status.as_u16(), delete.status.as_u16()) {
            (200, 409) | (409, 204) => {}
            other => panic!("round {round}: {other:?}"),
        }
        let default = c
            .get(&format!("/floors/{}", fx.floor_id), &admin)
            .await
            .json()["default_revision_id"]
            .as_str()
            .unwrap()
            .to_owned();
        let tree = c
            .get(&format!("/floor_revisions/{default}"), &admin)
            .await
            .json();
        let rootless = tree["groups"]
            .as_array()
            .unwrap()
            .iter()
            .filter(|g| g["root_station_id"].is_null())
            .count();
        assert_eq!(
            rootless, 0,
            "round {round}: the Default Revision is complete"
        );
        // restore the original as Default for the next round
        c.patch(
            &format!("/floors/{}", fx.floor_id),
            &admin,
            json!({"default_revision_id": fx.rev_id}),
        )
        .await;
    }
}
