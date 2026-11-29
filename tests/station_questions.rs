mod support;

use axum::{
    body::Body,
    http::{Method, Request},
};
use futures_util::{SinkExt, StreamExt};
use http_body_util::BodyExt;
use matara::{domain::principal::Scope, store::tokens::Holder};
use serde_json::{Value, json};
use std::{
    collections::HashMap,
    sync::atomic::{AtomicU32, Ordering},
    time::Duration,
};
use support::{
    app::{Reply, TestApp},
    fixtures::{insert_service_account, insert_user_with, mint_token},
};
use tokio::time::timeout;
use tokio_tungstenite::tungstenite::{Message, client::IntoClientRequest};
use uuid::Uuid;

const ALL: [Scope; 5] = [
    Scope::Read,
    Scope::Work,
    Scope::OutcomesWrite,
    Scope::FloorsWrite,
    Scope::Admin,
];
const RW: [Scope; 2] = [Scope::Read, Scope::Work];

struct Ctx {
    app: TestApp,
    addr: String,
    counter: AtomicU32,
    owner: Uuid,
    admin: String,
    member: String,
    member_id: Uuid,
    viewer: String,
}

struct Floor {
    id: String,
    rev: String,
    st: HashMap<&'static str, String>,
    workers: HashMap<&'static str, String>,
}

impl Floor {
    fn s(&self, n: &str) -> &str {
        &self.st[n]
    }
    fn w(&self, n: &str) -> &str {
        &self.workers[n]
    }
}

fn profiles_of(station: &str) -> Value {
    match station {
        "manager" => json!([
            {"name": "standard", "harness": "claude_code", "harness_settings": {"settings_json": {"permissions": {"allow": ["Bash(git:*)"]}}, "subagents": false, "builtin_skills": ["loop"]}, "model": "claude-sonnet-5-5", "effort": null, "when": "Most work", "cost_hint": null, "recommended": true},
            {"name": "deep", "harness": "claude_code", "harness_settings": {}, "model": "claude-opus-5-5", "effort": "high", "when": "Hard planning", "cost_hint": "about 3× standard", "recommended": false}
        ]),
        "impl-manager" => json!([
            {"name": "fast", "harness": "codex", "harness_settings": {"any": ["shape"]}, "model": "gpt-x", "effort": null, "when": "Small changes", "cost_hint": null, "recommended": false},
            {"name": "careful", "harness": "claude_code", "harness_settings": {}, "model": "claude-opus-5-5", "effort": null, "when": "Default", "cost_hint": null, "recommended": true}
        ]),
        _ => json!([]),
    }
}

impl Ctx {
    async fn new() -> Ctx {
        let app = TestApp::with(Default::default(), |c| {
            c.sse_heartbeat_interval = Duration::from_millis(400);
        })
        .await;
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap().to_string();
        let router = app.router.clone();
        tokio::spawn(async move { axum::serve(listener, router).await });
        let owner = insert_user_with(&app.db, "owner", "active").await;
        let admin_id = insert_user_with(&app.db, "admin", "active").await;
        let member_id = insert_user_with(&app.db, "member", "active").await;
        let viewer_id = insert_user_with(&app.db, "viewer", "active").await;
        let mint = |id, scopes: &'static [Scope]| {
            let app = &app;
            async move {
                mint_token(&app.db, &app.state.keys, Holder::User(id), scopes, None)
                    .await
                    .secret
            }
        };
        let admin = mint(admin_id, &ALL).await;
        let member = mint(member_id, &ALL).await;
        let viewer = mint(viewer_id, &[Scope::Read]).await;
        Ctx {
            app,
            addr,
            counter: AtomicU32::new(0),
            owner,
            admin,
            member,
            member_id,
            viewer,
        }
    }

    async fn user(&self, role: &str, scopes: &[Scope]) -> (Uuid, String) {
        let id = insert_user_with(&self.app.db, role, "active").await;
        let t = mint_token(
            &self.app.db,
            &self.app.state.keys,
            Holder::User(id),
            scopes,
            None,
        )
        .await
        .secret;
        (id, t)
    }

    async fn worker(&self, station: &str, scopes: &[Scope]) -> String {
        let sid = insert_service_account(
            &self.app.db,
            Some(station.parse().unwrap()),
            None,
            "active",
            self.owner,
        )
        .await;
        mint_token(
            &self.app.db,
            &self.app.state.keys,
            Holder::ServiceAccount(sid),
            scopes,
            None,
        )
        .await
        .secret
    }

    async fn call_key(
        &self,
        method: Method,
        path: &str,
        t: &str,
        body: Option<Value>,
        key: &str,
    ) -> Reply {
        let auth = format!("Bearer {t}");
        let mut h = vec![("authorization", auth.as_str())];
        if method != Method::GET {
            h.push(("idempotency-key", key));
        }
        if body.is_some() {
            h.push(("content-type", "application/json"));
        }
        let b = body.map(|b| b.to_string());
        self.app
            .request(method, &format!("/rest/v1{path}"), &h, b.as_deref())
            .await
    }

    async fn call(&self, method: Method, path: &str, t: &str, body: Option<Value>) -> Reply {
        let n = self.counter.fetch_add(1, Ordering::SeqCst);
        self.call_key(method, path, t, body, &format!("k-{n}"))
            .await
    }

    async fn get(&self, p: &str, t: &str) -> Reply {
        self.call(Method::GET, p, t, None).await
    }
    async fn post(&self, p: &str, t: &str, b: Value) -> Reply {
        self.call(Method::POST, p, t, Some(b)).await
    }
    async fn patch(&self, p: &str, t: &str, b: Value) -> Reply {
        self.call(Method::PATCH, p, t, Some(b)).await
    }

    fn ok(&self, r: Reply, status: u16) -> Value {
        assert_eq!(r.status, status, "{}", String::from_utf8_lossy(&r.body));
        r.json()
    }

    async fn made(&self, p: &str, t: &str, b: Value) -> Value {
        let r = self.post(p, t, b).await;
        self.ok(r, 201)
    }

    async fn floor(&self) -> Floor {
        let a = &self.admin;
        let name = format!("f-{}", Uuid::now_v7());
        let f = self
            .made("/floors", a, json!({"name": name, "top_group_name": "top"}))
            .await;
        let rev = f["default_revision_id"].as_str().unwrap().to_owned();
        let tree = self.ok(self.get(&format!("/floor_revisions/{rev}"), a).await, 200);
        let mut groups: HashMap<&str, String> = HashMap::new();
        groups.insert("top", tree["top_group_id"].as_str().unwrap().to_owned());
        let mut st = HashMap::new();
        let layout: [(&str, Option<&str>, &[&'static str]); 2] = [
            ("top", None, &["manager"]),
            ("impl", Some("top"), &["impl-manager", "build"]),
        ];
        for (g, parent, stations) in layout {
            if let Some(p) = parent {
                let r = self
                    .made(
                        "/station_groups",
                        a,
                        json!({"name": g, "parent_group_id": groups[p]}),
                    )
                    .await;
                groups.insert(g, r["id"].as_str().unwrap().to_owned());
            }
            for s in stations {
                let b = json!({
                    "name": s, "group_id": groups[g],
                    "title": format!("Title of {s}"),
                    "job": format!("{s} does its job."),
                    "prompt": format!("Private prompt of {s}"),
                    "profiles": profiles_of(s),
                });
                let r = self.made("/stations", a, b).await;
                st.insert(*s, r["id"].as_str().unwrap().to_owned());
            }
        }
        let mut workers = HashMap::new();
        for (n, id) in &st {
            workers.insert(*n, self.worker(id, &RW).await);
        }
        Floor {
            id: f["id"].as_str().unwrap().into(),
            rev,
            st,
            workers,
        }
    }

    async fn submit(&self, fl: &Floor, extra: Value) -> Value {
        let mut b =
            json!({"floor_id": fl.id, "title": "T", "request": "R", "budget_nano": "1000000"});
        for (k, v) in extra.as_object().unwrap() {
            b[k] = v.clone();
        }
        let wo = self.made("/work_orders", &self.member, b).await;
        self.commit(&wo, fl.w("manager")).await;
        wo
    }

    async fn child(&self, fl: &Floor, by: &str, parent: &str, to: &str, extra: Value) -> Reply {
        let mut b = json!({"parent_id": parent, "supplying_station_id": fl.s(to), "title": "C", "request": "r", "budget_nano": "1000"});
        for (k, v) in extra.as_object().unwrap() {
            b[k] = v.clone();
        }
        let r = self.post("/work_items", fl.w(by), b).await;
        if r.status == 201 {
            self.commit(&r.json(), fl.w(to)).await;
        }
        r
    }

    async fn commit(&self, item: &Value, supplier: &str) {
        let r = self
            .post(
                &format!("/work_items/{}/commit", s(&item["id"])),
                supplier,
                json!({"understanding": "understood"}),
            )
            .await;
        self.ok(r, 200);
    }

    async fn ask(&self, item: &str, t: &str, body: Value) -> Reply {
        self.post(&format!("/work_items/{item}/questions"), t, body)
            .await
    }

    async fn answer(&self, q: &str, t: &str, answer: &str) -> Reply {
        self.patch(&format!("/questions/{q}"), t, json!({"answer": answer}))
            .await
    }

    async fn events(&self, wo: &str) -> Vec<(String, Value)> {
        let rows: Vec<(String, Value)> = sqlx::query_as(
            "SELECT kind, detail FROM history_events WHERE work_order_id = $1 ORDER BY seq",
        )
        .bind(wo.parse::<Uuid>().unwrap())
        .fetch_all(&self.app.db.pool)
        .await
        .unwrap();
        rows
    }

    async fn sse(&self, token: &str, wo: &str) -> axum::response::Response {
        let b = Request::get(format!("/rest/v1/work_orders/{wo}/history/stream"))
            .header("authorization", format!("Bearer {token}"))
            .header("accept", "text/event-stream");
        tower::ServiceExt::oneshot(self.app.router.clone(), b.body(Body::empty()).unwrap())
            .await
            .unwrap()
    }
}

fn problem(r: &Reply, status: u16, code: &str) -> Value {
    assert_eq!(r.status, status, "{}", String::from_utf8_lossy(&r.body));
    let j = r.json();
    assert_eq!(j["code"], code, "{j}");
    j
}

fn field(r: &Reply, pointer: &str, sub: &str) {
    let j = problem(r, 422, "invalid_field");
    let hit = j["errors"]
        .as_array()
        .unwrap()
        .iter()
        .find(|e| e["pointer"] == pointer)
        .unwrap_or_else(|| panic!("no error at {pointer}: {j}"));
    assert_eq!(hit["code"], sub, "{j}");
}

fn s(v: &Value) -> &str {
    v.as_str().unwrap()
}

async fn sse_frames(resp: axum::response::Response, limit: Duration, want: &[&str]) -> Vec<Value> {
    let mut body = resp.into_body();
    let mut buf = String::new();
    let mut out: Vec<Value> = Vec::new();
    let end = tokio::time::Instant::now() + limit;
    while tokio::time::Instant::now() < end {
        let Ok(Some(Ok(f))) = timeout(end - tokio::time::Instant::now(), body.frame()).await else {
            break;
        };
        if let Some(d) = f.data_ref() {
            buf.push_str(&String::from_utf8_lossy(d));
        }
        while let Some(i) = buf.find("\n\n") {
            let raw: String = buf.drain(..i + 2).collect();
            for line in raw.lines() {
                if let Some(v) = line.strip_prefix("data:") {
                    out.push(serde_json::from_str(v.trim_start()).unwrap());
                }
            }
        }
        let kinds: Vec<&str> = out.iter().filter_map(|e| e["kind"].as_str()).collect();
        if want.iter().all(|w| kinds.contains(w)) {
            break;
        }
    }
    out
}

type Ws =
    tokio_tungstenite::WebSocketStream<tokio_tungstenite::MaybeTlsStream<tokio::net::TcpStream>>;

async fn ws_open(c: &Ctx, token: &str) -> Ws {
    let mut req = format!("ws://{}/websocket/v1", c.addr)
        .into_client_request()
        .unwrap();
    req.headers_mut()
        .insert("authorization", format!("Bearer {token}").parse().unwrap());
    tokio_tungstenite::connect_async(req).await.unwrap().0
}

async fn ws_send(ws: &mut Ws, v: Value) {
    ws.send(Message::text(v.to_string())).await.unwrap();
}

async fn ws_recv(ws: &mut Ws) -> Value {
    loop {
        match timeout(Duration::from_secs(10), ws.next())
            .await
            .expect("a message in time")
        {
            Some(Ok(Message::Text(t))) => return serde_json::from_str(t.as_str()).unwrap(),
            Some(Ok(Message::Ping(_) | Message::Pong(_))) => {}
            other => panic!("unexpected {other:?}"),
        }
    }
}

async fn ws_until(ws: &mut Ws, pred: impl Fn(&Value) -> bool) -> Value {
    loop {
        let m = ws_recv(ws).await;
        if pred(&m) {
            return m;
        }
    }
}

#[tokio::test]
async fn station_1_11_a_station_worker_reads_its_own_prompt_and_only_title_job_profiles_of_others()
{
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let (mgr, imp) = (fl.s("manager"), fl.s("impl-manager"));

    let own = c.ok(
        c.get(&format!("/stations/{imp}"), fl.w("impl-manager"))
            .await,
        200,
    );
    assert_eq!(own["prompt"], "Private prompt of impl-manager");
    assert_eq!(own["title"], "Title of impl-manager");
    assert_eq!(own["job"], "impl-manager does its job.");
    assert_eq!(own["profiles"], profiles_of("impl-manager"));

    let other = c.ok(
        c.get(&format!("/stations/{mgr}"), fl.w("impl-manager"))
            .await,
        200,
    );
    assert!(other.get("prompt").is_none(), "{other}");
    assert_eq!(other["title"], "Title of manager");
    assert_eq!(other["job"], "manager does its job.");
    assert_eq!(other["profiles"], profiles_of("manager"));

    let tree = c.ok(
        c.get(
            &format!("/floor_revisions/{}", fl.rev),
            fl.w("impl-manager"),
        )
        .await,
        200,
    );
    for st in tree["stations"].as_array().unwrap() {
        if st["id"] == imp {
            assert_eq!(st["prompt"], "Private prompt of impl-manager");
        } else {
            assert!(st.get("prompt").is_none(), "{st}");
            assert!(st["job"].is_string() && st["profiles"].is_array());
        }
    }
    let list = c.ok(
        c.get(
            &format!("/stations?floor_revision_id={}", fl.rev),
            fl.w("build"),
        )
        .await,
        200,
    );
    for st in list["data"].as_array().unwrap() {
        assert_eq!(
            st.get("prompt").is_some(),
            st["id"] == fl.s("build"),
            "{st}"
        );
    }

    for token in [&c.viewer, &c.member, &c.admin] {
        let tree = c.ok(
            c.get(&format!("/floor_revisions/{}", fl.rev), token).await,
            200,
        );
        for st in tree["stations"].as_array().unwrap() {
            assert!(s(&st["prompt"]).starts_with("Private prompt of"), "{st}");
        }
        let one = c.ok(c.get(&format!("/stations/{mgr}"), token).await, 200);
        assert_eq!(one["prompt"], "Private prompt of manager");
    }
}

#[tokio::test]
async fn station_1_11_title_job_prompt_and_profiles_are_validated() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let path = format!("/stations/{}", fl.s("build"));
    let r = c
        .patch(&path, &c.admin, json!({"title": "x".repeat(201)}))
        .await;
    field(&r, "/title", "too_long");
    let r = c
        .patch(&path, &c.admin, json!({"job": "x".repeat(501)}))
        .await;
    field(&r, "/job", "too_long");
    let r = c
        .patch(&path, &c.admin, json!({"prompt": "x".repeat(10_001)}))
        .await;
    field(&r, "/prompt", "too_long");
    let ok = c.ok(
        c.patch(&path, &c.admin, json!({"prompt": "é".repeat(10_000)}))
            .await,
        200,
    );
    assert_eq!(ok["prompt"].as_str().unwrap().chars().count(), 10_000);

    let p = |name: &str, rec: bool| json!({"name": name, "harness": "h", "model": "m", "when": "w", "recommended": rec});
    let r = c
        .patch(
            &path,
            &c.admin,
            json!({"profiles": [p("a", true), p("b", true)]}),
        )
        .await;
    field(&r, "/profiles", "invalid_format");
    let r = c
        .patch(&path, &c.admin, json!({"profiles": [p("a", false)]}))
        .await;
    field(&r, "/profiles", "invalid_format");
    let r = c
        .patch(
            &path,
            &c.admin,
            json!({"profiles": [p("a", true), p("a", false)]}),
        )
        .await;
    field(&r, "/profiles/1/name", "invalid_format");
    let r = c
        .patch(&path, &c.admin, json!({"profiles": [p("Bad Key", true)]}))
        .await;
    field(&r, "/profiles/0/name", "invalid_format");
    let r = c
        .patch(&path, &c.admin, json!({"profiles": [{"name": "a", "harness": "h".repeat(65), "model": "", "effort": "e".repeat(33), "when": "w".repeat(501), "cost_hint": "c".repeat(201), "recommended": true}]}))
        .await;
    for (ptr, code) in [
        ("/profiles/0/harness", "too_long"),
        ("/profiles/0/model", "required"),
        ("/profiles/0/effort", "too_long"),
        ("/profiles/0/when", "too_long"),
        ("/profiles/0/cost_hint", "too_long"),
    ] {
        field(&r, ptr, code);
    }
    for bad in [json!([]), json!("x"), json!(null)] {
        let r = c
            .patch(&path, &c.admin, json!({"profiles": [{"name": "a", "harness": "h", "harness_settings": bad, "model": "m", "when": "w", "recommended": true}]}))
            .await;
        field(&r, "/profiles/0/harness_settings", "invalid_format");
    }
    let r = c
        .patch(&path, &c.admin, json!({"profiles": [{"name": "a", "harness": "h", "harness_settings": {"x": "y".repeat(65_536)}, "model": "m", "when": "w", "recommended": true}]}))
        .await;
    field(&r, "/profiles/0/harness_settings", "too_long");
    let without = c.ok(
        c.patch(&path, &c.admin, json!({"profiles": [p("a", true)]}))
            .await,
        200,
    );
    assert_eq!(
        without["profiles"][0]["harness_settings"],
        json!({}),
        "harness_settings default to an empty object"
    );
    let r = c.patch(&path, &c.admin, json!({"profiles": null})).await;
    field(&r, "/profiles", "not_allowed");

    let cleared = c.ok(
        c.patch(
            &path,
            &c.admin,
            json!({"title": null, "job": null, "prompt": null, "profiles": []}),
        )
        .await,
        200,
    );
    assert_eq!(
        (
            &cleared["title"],
            &cleared["job"],
            &cleared["prompt"],
            &cleared["profiles"]
        ),
        (&Value::Null, &Value::Null, &Value::Null, &json!([]))
    );
    let r = c
        .post(
            "/stations",
            &c.admin,
            json!({"name": "x", "group_id": "00000000-0000-7000-8000-000000000000", "profiles": [p("a", false)]}),
        )
        .await;
    field(&r, "/profiles", "invalid_format");
}

#[tokio::test]
async fn revisions_2_2_station_config_freezes_on_submission_and_a_fork_copies_it() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    c.submit(&fl, json!({})).await;
    let r = c
        .patch(
            &format!("/stations/{}", fl.s("manager")),
            &c.admin,
            json!({"prompt": "changed"}),
        )
        .await;
    problem(&r, 409, "revision_frozen");
    let r = c
        .patch(
            &format!("/stations/{}", fl.s("manager")),
            &c.admin,
            json!({"profiles": []}),
        )
        .await;
    problem(&r, 409, "revision_frozen");

    let fork = c
        .made(
            "/floor_revisions",
            &c.admin,
            json!({"from_revision_id": fl.rev}),
        )
        .await;
    assert_ne!(fork["id"], fl.rev);
    let by_name: HashMap<String, Value> = fork["stations"]
        .as_array()
        .unwrap()
        .iter()
        .map(|st| (s(&st["name"]).to_owned(), st.clone()))
        .collect();
    for name in ["manager", "impl-manager", "build"] {
        let st = &by_name[name];
        assert_ne!(st["id"], fl.s(name));
        assert_eq!(st["title"], format!("Title of {name}"));
        assert_eq!(st["job"], format!("{name} does its job."));
        assert_eq!(st["prompt"], format!("Private prompt of {name}"));
        assert_eq!(st["profiles"], profiles_of(name));
    }
    let changed = c.ok(
        c.patch(
            &format!("/stations/{}", s(&by_name["manager"]["id"])),
            &c.admin,
            json!({"prompt": "only the fork changes"}),
        )
        .await,
        200,
    );
    assert_eq!(changed["prompt"], "only the fork changes");
    let original = c.ok(
        c.get(&format!("/stations/{}", fl.s("manager")), &c.admin)
            .await,
        200,
    );
    assert_eq!(original["prompt"], "Private prompt of manager");
}

#[tokio::test]
async fn profile_t1_t2_without_a_profile_the_recommended_one_is_used() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let wo = c.submit(&fl, json!({})).await;
    assert_eq!(wo["profile"], "standard");
    let wo2 = c.submit(&fl, json!({"profile": "deep"})).await;
    assert_eq!(wo2["profile"], "deep");
    let r = c
        .post(
            "/work_orders",
            &c.member,
            json!({"floor_id": fl.id, "title": "T", "request": "R", "budget_nano": "1", "profile": "nope"}),
        )
        .await;
    field(&r, "/profile", "invalid_reference");

    let wo_id = s(&wo["id"]);
    let ch = c.ok(
        c.child(&fl, "manager", wo_id, "impl-manager", json!({}))
            .await,
        201,
    );
    assert_eq!(ch["profile"], "careful");
    let ch2 = c.ok(
        c.child(
            &fl,
            "manager",
            wo_id,
            "impl-manager",
            json!({"profile": "fast"}),
        )
        .await,
        201,
    );
    assert_eq!(ch2["profile"], "fast");
    let r = c
        .child(
            &fl,
            "manager",
            wo_id,
            "impl-manager",
            json!({"profile": "standard"}),
        )
        .await;
    field(&r, "/profile", "invalid_reference");

    let imp = c.ok(
        c.child(&fl, "manager", wo_id, "impl-manager", json!({}))
            .await,
        201,
    );
    let none = c.ok(
        c.child(&fl, "impl-manager", s(&imp["id"]), "build", json!({}))
            .await,
        201,
    );
    assert_eq!(
        none["profile"],
        Value::Null,
        "a Station without profiles gives none"
    );
    let r = c
        .child(
            &fl,
            "impl-manager",
            s(&imp["id"]),
            "build",
            json!({"profile": "any"}),
        )
        .await;
    field(&r, "/profile", "invalid_reference");

    let ev = c.events(wo_id).await;
    let submitted = &ev.iter().find(|e| e.0 == "submitted").unwrap().1;
    assert_eq!(submitted["profile"], "standard");
    let created: Vec<&Value> = ev
        .iter()
        .filter(|e| e.0 == "created")
        .map(|e| &e.1)
        .collect();
    assert_eq!(created[0]["profile"], "careful");
    assert_eq!(created[1]["profile"], "fast");
}

#[tokio::test]
async fn profile_the_customer_may_change_it_until_accepted_and_history_records_it() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let wo = c.submit(&fl, json!({})).await;
    let wo_id = s(&wo["id"]);
    let path = format!("/work_items/{wo_id}");

    let changed = c.ok(
        c.patch(&path, &c.member, json!({"profile": "deep"})).await,
        200,
    );
    assert_eq!(changed["profile"], "deep");
    assert_eq!(changed["kind"], "work_order");
    let r = c.patch(&path, &c.member, json!({"profile": "nope"})).await;
    field(&r, "/profile", "invalid_reference");
    let r = c.patch(&path, &c.member, json!({"profile": null})).await;
    field(&r, "/profile", "not_allowed");
    let r = c
        .patch(&path, &c.viewer, json!({"profile": "standard"}))
        .await;
    problem(&r, 403, "forbidden");
    let r = c
        .patch(&path, fl.w("manager"), json!({"profile": "standard"}))
        .await;
    problem(&r, 403, "forbidden");
    let same = c.ok(
        c.patch(&path, &c.member, json!({"profile": "deep"})).await,
        200,
    );
    assert_eq!(same["profile"], "deep");

    let ch = c.ok(
        c.child(&fl, "manager", wo_id, "impl-manager", json!({}))
            .await,
        201,
    );
    let cpath = format!("/work_items/{}", s(&ch["id"]));
    let r = c
        .patch(&cpath, fl.w("impl-manager"), json!({"profile": "fast"}))
        .await;
    problem(&r, 403, "forbidden");
    let r = c.patch(&cpath, &c.member, json!({"profile": "fast"})).await;
    problem(&r, 403, "forbidden");
    let r = c
        .patch(&cpath, fl.w("build"), json!({"profile": "fast"}))
        .await;
    problem(&r, 404, "not_found");
    let ok = c.ok(
        c.patch(&cpath, fl.w("manager"), json!({"profile": "fast"}))
            .await,
        200,
    );
    assert_eq!(ok["profile"], "fast");

    c.ok(
        c.post(
            &format!("{cpath}/return"),
            fl.w("impl-manager"),
            json!({"result": "done"}),
        )
        .await,
        200,
    );
    c.ok(
        c.post(&format!("{cpath}/accept"), fl.w("manager"), json!({}))
            .await,
        200,
    );
    let r = c
        .patch(&cpath, fl.w("manager"), json!({"profile": "careful"}))
        .await;
    problem(&r, 409, "invalid_state");

    let changes: Vec<Value> = c
        .events(wo_id)
        .await
        .into_iter()
        .filter(|e| e.0 == "profile_changed")
        .map(|e| e.1)
        .collect();
    assert_eq!(changes.len(), 2, "an unchanged value writes nothing");
    assert_eq!(
        (&changes[0]["old"], &changes[0]["new"]),
        (&json!("standard"), &json!("deep"))
    );
    assert_eq!(
        (&changes[1]["old"], &changes[1]["new"]),
        (&json!("careful"), &json!("fast"))
    );
}

#[tokio::test]
async fn questions_8_every_right_ask_read_answer() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let wo = c.submit(&fl, json!({})).await;
    let wo_id = s(&wo["id"]);
    let ch = c.ok(
        c.child(&fl, "manager", wo_id, "impl-manager", json!({}))
            .await,
        201,
    );
    let ch_id = s(&ch["id"]);

    let up = c.ok(
        c.ask(
            ch_id,
            fl.w("impl-manager"),
            json!({"text": "Which repo?", "wait": true}),
        )
        .await,
        201,
    );
    assert_eq!(up["kind"], "question");
    assert_eq!(up["work_item_id"], ch_id);
    assert_eq!(up["state"], "open");
    assert_eq!(up["wait"], true);
    assert_eq!(up["asked_by"]["kind"], "station");
    assert_eq!(up["asked_by"]["id"], fl.s("impl-manager"));
    assert_eq!(
        up["asked_to"],
        json!({"kind": "station", "id": fl.s("manager"), "name": "manager"})
    );
    assert_eq!(up["answer"], Value::Null);

    let down = c.ok(
        c.ask(ch_id, fl.w("manager"), json!({"text": "Status?"}))
            .await,
        201,
    );
    assert_eq!(down["wait"], false);
    assert_eq!(down["asked_to"]["id"], fl.s("impl-manager"));

    let to_user = c.ok(
        c.ask(wo_id, fl.w("manager"), json!({"text": "Budget ok?"}))
            .await,
        201,
    );
    assert_eq!(to_user["asked_to"]["kind"], "user");
    assert_eq!(to_user["asked_to"]["id"], c.member_id.to_string());

    let r = c.ask(ch_id, &c.member, json!({"text": "x"})).await;
    problem(&r, 403, "forbidden");
    let r = c.ask(ch_id, &c.admin, json!({"text": "x"})).await;
    problem(&r, 403, "forbidden");
    let r = c.ask(ch_id, fl.w("build"), json!({"text": "x"})).await;
    problem(&r, 404, "not_found");
    let r = c
        .ask(wo_id, fl.w("impl-manager"), json!({"text": "x"}))
        .await;
    problem(&r, 404, "not_found");
    let read_only = c.worker(fl.s("impl-manager"), &[Scope::Read]).await;
    let r = c.ask(ch_id, &read_only, json!({"text": "x"})).await;
    problem(&r, 403, "forbidden");
    let r = c
        .ask(ch_id, fl.w("impl-manager"), json!({"text": ""}))
        .await;
    field(&r, "/text", "required");
    let r = c
        .ask(
            ch_id,
            fl.w("impl-manager"),
            json!({"text": "x".repeat(20_001)}),
        )
        .await;
    field(&r, "/text", "too_long");

    for t in [&c.viewer, fl.w("manager"), fl.w("impl-manager")] {
        let list = c.ok(
            c.get(&format!("/work_items/{ch_id}/questions"), t).await,
            200,
        );
        let ids: Vec<&Value> = list["data"]
            .as_array()
            .unwrap()
            .iter()
            .map(|q| &q["id"])
            .collect();
        assert_eq!(ids, [&up["id"], &down["id"]]);
        c.ok(c.get(&format!("/questions/{}", s(&up["id"])), t).await, 200);
    }
    let r = c
        .get(&format!("/questions/{}", s(&up["id"])), fl.w("build"))
        .await;
    problem(&r, 404, "not_found");
    let r = c
        .get(&format!("/work_items/{ch_id}/questions"), fl.w("build"))
        .await;
    problem(&r, 404, "not_found");
    let r = c
        .get(
            &format!("/questions/{}", s(&to_user["id"])),
            fl.w("impl-manager"),
        )
        .await;
    problem(&r, 404, "not_found");

    let upq = s(&up["id"]);
    let r = c.answer(upq, fl.w("impl-manager"), "self").await;
    problem(&r, 403, "forbidden");
    let r = c.answer(upq, &c.member, "user").await;
    problem(&r, 403, "forbidden");
    let r = c.answer(upq, fl.w("build"), "other").await;
    problem(&r, 404, "not_found");
    let mgr_read_only = c.worker(fl.s("manager"), &[Scope::Read]).await;
    let r = c.answer(upq, &mgr_read_only, "no work scope").await;
    problem(&r, 403, "forbidden");
    let r = c.answer(upq, fl.w("manager"), "").await;
    field(&r, "/answer", "required");
    let answered = c.ok(c.answer(upq, fl.w("manager"), "The main one").await, 200);
    assert_eq!(answered["state"], "answered");
    assert_eq!(answered["answer"], "The main one");
    assert_eq!(answered["answered_by"]["kind"], "station");
    assert_eq!(answered["answered_by"]["id"], fl.s("manager"));
    assert!(answered["answered_at"].is_string());
    let r = c.answer(upq, fl.w("manager"), "again").await;
    problem(&r, 409, "invalid_state");

    let dq = s(&down["id"]);
    let r = c.answer(dq, fl.w("manager"), "self").await;
    problem(&r, 403, "forbidden");
    c.ok(c.answer(dq, fl.w("impl-manager"), "fine").await, 200);

    let uq = s(&to_user["id"]);
    let r = c
        .answer(uq, &c.admin, "an admin is not the one asked")
        .await;
    problem(&r, 403, "forbidden");
    let ua = c.ok(c.answer(uq, &c.member, "yes").await, 200);
    assert_eq!(
        ua["answered_by"],
        json!({"kind": "user", "id": c.member_id.to_string(), "name": "u"})
    );

    let (req_id, req_token) = c.user("member", &ALL).await;
    let wo2 = c
        .submit(&fl, json!({"customer_id": req_id.to_string()}))
        .await;
    let q2 = c.ok(
        c.ask(s(&wo2["id"]), fl.w("manager"), json!({"text": "?"}))
            .await,
        201,
    );
    assert_eq!(
        q2["asked_to"]["id"],
        req_id.to_string(),
        "the Work Order's customer is asked"
    );
    let r = c
        .answer(s(&q2["id"]), &c.member, "the submitter is not the customer")
        .await;
    problem(&r, 403, "forbidden");
    c.ok(c.answer(s(&q2["id"]), &req_token, "ok").await, 200);
}

#[tokio::test]
async fn questions_a_station_forwards_a_question_to_its_own_customer() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let wo = c.submit(&fl, json!({})).await;
    let wo_id = s(&wo["id"]);
    let imp = c.ok(
        c.child(&fl, "manager", wo_id, "impl-manager", json!({}))
            .await,
        201,
    );
    let build = c.ok(
        c.child(&fl, "impl-manager", s(&imp["id"]), "build", json!({}))
            .await,
        201,
    );
    let asked = c.ok(
        c.ask(
            s(&build["id"]),
            fl.w("build"),
            json!({"text": "Which DB?", "wait": true}),
        )
        .await,
        201,
    );
    let fwd = c.ok(
        c.ask(
            s(&imp["id"]),
            fl.w("impl-manager"),
            json!({"text": "Build asks: which DB?", "wait": true, "regarding_id": asked["id"]}),
        )
        .await,
        201,
    );
    assert_eq!(fwd["regarding_id"], asked["id"]);
    assert_eq!(fwd["asked_to"]["id"], fl.s("manager"));

    let r = c
        .ask(
            s(&build["id"]),
            fl.w("impl-manager"),
            json!({"text": "down", "regarding_id": asked["id"]}),
        )
        .await;
    field(&r, "/regarding_id", "not_allowed");
    let r = c
        .ask(
            s(&imp["id"]),
            fl.w("manager"),
            json!({"text": "not asked to me", "regarding_id": asked["id"]}),
        )
        .await;
    field(&r, "/regarding_id", "invalid_reference");
    let r = c
        .ask(
            s(&imp["id"]),
            fl.w("impl-manager"),
            json!({"text": "x", "regarding_id": Uuid::now_v7().to_string()}),
        )
        .await;
    field(&r, "/regarding_id", "invalid_reference");
    c.ok(
        c.answer(s(&asked["id"]), fl.w("impl-manager"), "Postgres")
            .await,
        200,
    );
    let r = c
        .ask(
            s(&imp["id"]),
            fl.w("impl-manager"),
            json!({"text": "x", "regarding_id": asked["id"]}),
        )
        .await;
    problem(&r, 409, "invalid_state");
}

#[tokio::test]
async fn questions_close_unanswered_when_their_item_is_accepted() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let wo = c.submit(&fl, json!({})).await;
    let wo_id = s(&wo["id"]);
    let ch = c.ok(
        c.child(&fl, "manager", wo_id, "impl-manager", json!({}))
            .await,
        201,
    );
    let ch_id = s(&ch["id"]);
    let open = c.ok(
        c.ask(ch_id, fl.w("impl-manager"), json!({"text": "a"}))
            .await,
        201,
    );
    let done = c.ok(
        c.ask(ch_id, fl.w("impl-manager"), json!({"text": "b"}))
            .await,
        201,
    );
    c.ok(c.answer(s(&done["id"]), fl.w("manager"), "b!").await, 200);
    let on_wo = c.ok(
        c.ask(wo_id, fl.w("manager"), json!({"text": "c"})).await,
        201,
    );

    c.ok(
        c.post(
            &format!("/work_items/{ch_id}/return"),
            fl.w("impl-manager"),
            json!({"result": "r"}),
        )
        .await,
        200,
    );
    c.ok(
        c.post(
            &format!("/work_items/{ch_id}/accept"),
            fl.w("manager"),
            json!({}),
        )
        .await,
        200,
    );
    let closed = c.ok(
        c.get(&format!("/questions/{}", s(&open["id"])), &c.admin)
            .await,
        200,
    );
    assert_eq!(closed["state"], "closed");
    assert!(closed["closed_at"].is_string());
    assert_eq!(closed["answer"], Value::Null);
    let still = c.ok(
        c.get(&format!("/questions/{}", s(&done["id"])), &c.admin)
            .await,
        200,
    );
    assert_eq!(still["state"], "answered");
    let other = c.ok(
        c.get(&format!("/questions/{}", s(&on_wo["id"])), &c.admin)
            .await,
        200,
    );
    assert_eq!(
        other["state"], "open",
        "only Questions about the accepted item close"
    );
    let r = c.answer(s(&open["id"]), fl.w("manager"), "too late").await;
    problem(&r, 409, "invalid_state");
    let r = c
        .ask(ch_id, fl.w("impl-manager"), json!({"text": "after"}))
        .await;
    problem(&r, 409, "invalid_state");

    let ev = c.events(wo_id).await;
    let closed_ev: Vec<&Value> = ev
        .iter()
        .filter(|e| e.0 == "question_closed")
        .map(|e| &e.1)
        .collect();
    assert_eq!(closed_ev.len(), 1);
    assert_eq!(closed_ev[0]["question_id"], open["id"]);
    let accepted = ev.iter().position(|e| e.0 == "accepted").unwrap();
    let closed_at = ev.iter().position(|e| e.0 == "question_closed").unwrap();
    assert!(closed_at > accepted);
}

#[tokio::test]
async fn questions_asking_is_idempotent_per_key() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let wo = c.submit(&fl, json!({})).await;
    let path = format!("/work_items/{}/questions", s(&wo["id"]));
    let b = json!({"text": "once"});
    let a = c
        .call_key(
            Method::POST,
            &path,
            fl.w("manager"),
            Some(b.clone()),
            "same",
        )
        .await;
    let a = c.ok(a, 201);
    let again = c
        .call_key(Method::POST, &path, fl.w("manager"), Some(b), "same")
        .await;
    assert_eq!(again.header("idempotent-replayed"), "true");
    assert_eq!(c.ok(again, 201)["id"], a["id"]);
    let other = c
        .call_key(
            Method::POST,
            &path,
            fl.w("manager"),
            Some(json!({"text": "twice"})),
            "same",
        )
        .await;
    problem(&other, 422, "idempotency_key_reused");
    let r = c.answer(s(&a["id"]), &c.member, "x").await;
    c.ok(r, 200);
    let qs = c.ok(c.get(&path, &c.admin).await, 200);
    assert_eq!(qs["data"].as_array().unwrap().len(), 1);
}

#[tokio::test]
async fn history_6_question_and_profile_events_reach_sse_and_the_websocket() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let wo = c.submit(&fl, json!({})).await;
    let wo_id = s(&wo["id"]).to_owned();
    let ch = c.ok(
        c.child(&fl, "manager", &wo_id, "impl-manager", json!({}))
            .await,
        201,
    );
    let ch_id = s(&ch["id"]).to_owned();

    let mut ws = ws_open(&c, &c.member).await;
    let mut watch = ws_open(&c, &c.member).await;
    ws_send(
        &mut watch,
        json!({"type": "subscribe", "id": "s", "work_order_id": wo_id}),
    )
    .await;
    ws_until(&mut watch, |m| m["type"] == "subscribed").await;
    let mut ws_worker = ws_open(&c, fl.w("impl-manager")).await;
    ws_send(
        &mut ws_worker,
        json!({"type": "subscribe", "id": "s", "work_order_id": wo_id}),
    )
    .await;
    ws_until(&mut ws_worker, |m| m["type"] == "subscribed").await;

    c.ok(
        c.patch(
            &format!("/work_items/{wo_id}"),
            &c.member,
            json!({"profile": "deep"}),
        )
        .await,
        200,
    );
    let q = c.ok(
        c.ask(
            &wo_id,
            fl.w("manager"),
            json!({"text": "Go ahead?", "wait": true}),
        )
        .await,
        201,
    );
    ws_send(
        &mut ws,
        json!({"type": "command", "id": "c1", "idempotency_key": "ans-1", "action": "answer_question", "question_id": q["id"], "answer": "Yes"}),
    )
    .await;
    let res = ws_until(&mut ws, |m| m["type"] == "result" && m["id"] == "c1").await;
    assert_eq!(res["data"]["state"], "answered");
    assert_eq!(res["data"]["answer"], "Yes");
    ws_send(
        &mut ws,
        json!({"type": "command", "id": "c2", "idempotency_key": "ans-2", "action": "answer_question", "question_id": q["id"], "answer": "Again"}),
    )
    .await;
    let err = ws_until(&mut ws, |m| m["type"] == "error" && m["id"] == "c2").await;
    assert_eq!(err["error"]["code"], "invalid_state");
    ws_send(
        &mut ws,
        json!({"type": "command", "id": "c3", "idempotency_key": "ans-3", "action": "answer_question", "answer": "No id"}),
    )
    .await;
    let err = ws_until(&mut ws, |m| m["type"] == "error" && m["id"] == "c3").await;
    assert_eq!(err["error"]["code"], "invalid_field");

    let cq = c.ok(
        c.ask(&ch_id, fl.w("impl-manager"), json!({"text": "Close me"}))
            .await,
        201,
    );
    c.ok(
        c.post(
            &format!("/work_items/{ch_id}/return"),
            fl.w("impl-manager"),
            json!({"result": "r"}),
        )
        .await,
        200,
    );
    c.ok(
        c.post(
            &format!("/work_items/{ch_id}/accept"),
            fl.w("manager"),
            json!({}),
        )
        .await,
        200,
    );

    let want = [
        "profile_changed",
        "question_asked",
        "question_answered",
        "question_closed",
    ];
    let frames = sse_frames(
        c.sse(&c.member, &wo_id).await,
        Duration::from_secs(5),
        &want,
    )
    .await;
    let kinds: Vec<&str> = frames.iter().filter_map(|e| e["kind"].as_str()).collect();
    for w in want {
        assert!(kinds.contains(&w), "{w} not on SSE: {kinds:?}");
    }
    let asked = frames
        .iter()
        .find(|e| e["kind"] == "question_asked")
        .unwrap();
    assert_eq!(asked["detail"]["question_id"], q["id"]);
    assert_eq!(asked["detail"]["text"], "Go ahead?");
    assert_eq!(asked["detail"]["wait"], true);
    assert_eq!(asked["actor_station_id"], fl.s("manager"));
    let answered = frames
        .iter()
        .find(|e| e["kind"] == "question_answered")
        .unwrap();
    assert_eq!(answered["detail"]["answer"], "Yes");
    assert_eq!(answered["actor_kind"], "user");
    let closed = frames
        .iter()
        .find(|e| e["kind"] == "question_closed")
        .unwrap();
    assert_eq!(closed["detail"]["question_id"], cq["id"]);
    assert_eq!(closed["work_item_id"], ch_id);

    let mut seen: Vec<String> = Vec::new();
    while !want.iter().all(|w| seen.iter().any(|k| k == w)) {
        let m = ws_until(&mut watch, |m| m["type"] == "history_event").await;
        seen.push(s(&m["event"]["kind"]).to_owned());
    }
    let mut worker_seen: Vec<(String, String)> = Vec::new();
    while !worker_seen.iter().any(|(k, _)| k == "question_closed") {
        let m = ws_until(&mut ws_worker, |m| m["type"] == "history_event").await;
        worker_seen.push((
            s(&m["event"]["kind"]).to_owned(),
            s(&m["event"]["work_item_id"]).to_owned(),
        ));
    }
    assert!(
        worker_seen.iter().all(|(_, item)| *item == ch_id),
        "a Station Worker sees only events of items it may read: {worker_seen:?}"
    );
    assert!(worker_seen.iter().any(|(k, _)| k == "question_asked"));
}
