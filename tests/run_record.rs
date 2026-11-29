//! The run record of a Work Item (ADR-0022): `wanted`, worked out by Matara, and `actual`, reported by the
//! supplying Station's Worker.

mod support;

use axum::http::Method;
use matara::{domain::principal::Scope, store::tokens::Holder};
use serde_json::{Value, json};
use std::{
    collections::HashMap,
    sync::atomic::{AtomicU32, Ordering},
};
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
const RW: [Scope; 2] = [Scope::Read, Scope::Work];

struct Ctx {
    app: TestApp,
    counter: AtomicU32,
    owner: Uuid,
    admin: String,
    member: String,
}

struct Floor {
    id: String,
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

/// One History Event: kind, Work Item, actor kind, target Station, detail.
type Ev = (String, String, String, Option<Uuid>, Value);

impl Ctx {
    async fn new() -> Ctx {
        let app = TestApp::new().await;
        let owner = insert_user_with(&app.db, "owner", "active").await;
        let admin_id = insert_user_with(&app.db, "admin", "active").await;
        let member_id = insert_user_with(&app.db, "member", "active").await;
        let admin = mint_token(&app.db, &app.state.keys, Holder::User(admin_id), &ALL, None)
            .await
            .secret;
        let member = mint_token(
            &app.db,
            &app.state.keys,
            Holder::User(member_id),
            &ALL,
            None,
        )
        .await
        .secret;
        Ctx {
            app,
            counter: AtomicU32::new(0),
            owner,
            admin,
            member,
        }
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

    async fn call(&self, method: Method, path: &str, t: &str, body: Option<Value>) -> Reply {
        let key = format!("k-{}", self.counter.fetch_add(1, Ordering::SeqCst));
        let auth = format!("Bearer {t}");
        let mut h = vec![("authorization", auth.as_str())];
        if method != Method::GET {
            h.push(("idempotency-key", key.as_str()));
        }
        if body.is_some() {
            h.push(("content-type", "application/json"));
        }
        let b = body.map(|b| b.to_string());
        self.app
            .request(method, &format!("/rest/v1{path}"), &h, b.as_deref())
            .await
    }

    async fn get(&self, p: &str, t: &str) -> Reply {
        self.call(Method::GET, p, t, None).await
    }

    async fn post(&self, p: &str, t: &str, b: Value) -> Reply {
        self.call(Method::POST, p, t, Some(b)).await
    }

    async fn report(&self, item: &str, t: &str, b: Value) -> Reply {
        self.call(
            Method::PUT,
            &format!("/work_items/{item}/actual"),
            t,
            Some(b),
        )
        .await
    }

    async fn session(&self, item: &str, t: &str, b: Value) -> Reply {
        self.call(
            Method::PUT,
            &format!("/work_items/{item}/session"),
            t,
            Some(b),
        )
        .await
    }

    fn ok(&self, r: Reply, status: u16) -> Value {
        assert_eq!(r.status, status, "{}", String::from_utf8_lossy(&r.body));
        r.json()
    }

    async fn item(&self, id: &str) -> Value {
        self.ok(
            self.get(&format!("/work_items/{id}"), &self.admin).await,
            200,
        )
    }

    async fn floor(&self) -> Floor {
        let a = &self.admin;
        let name = format!("f-{}", Uuid::now_v7());
        let r = self
            .post("/floors", a, json!({"name": name, "top_group_name": "top"}))
            .await;
        let f = self.ok(r, 201);
        let rev = f["default_revision_id"].as_str().unwrap().to_owned();
        let tree = self.ok(self.get(&format!("/floor_revisions/{rev}"), a).await, 200);
        let top = tree["top_group_id"].as_str().unwrap().to_owned();
        let r = self
            .post(
                "/station_groups",
                a,
                json!({"name": "impl", "parent_group_id": top}),
            )
            .await;
        let imp = self.ok(r, 201)["id"].as_str().unwrap().to_owned();
        let mut st = HashMap::new();
        for (s, g) in [("manager", &top), ("impl-manager", &imp), ("build", &imp)] {
            let r = self
                .post("/stations", a, json!({"name": s, "group_id": g}))
                .await;
            st.insert(s, self.ok(r, 201)["id"].as_str().unwrap().to_owned());
        }
        let mut workers = HashMap::new();
        for (n, id) in &st {
            workers.insert(*n, self.worker(id, &RW).await);
        }
        Floor {
            id: f["id"].as_str().unwrap().into(),
            st,
            workers,
        }
    }

    async fn submit(&self, fl: &Floor) -> Value {
        let r = self
            .post(
                "/work_orders",
                &self.member,
                json!({"floor_id": fl.id, "title": "T", "request": "R", "budget_nano": "1000000"}),
            )
            .await;
        self.ok(r, 201)
    }

    async fn child(&self, fl: &Floor, parent: &str) -> Value {
        let b = json!({"parent_id": parent, "supplying_station_id": fl.s("impl-manager"), "title": "C", "request": "r", "budget_nano": "1000"});
        let r = self.post("/work_items", fl.w("manager"), b).await;
        self.ok(r, 201)
    }

    async fn act(&self, item: &str, verb: &str, t: &str, b: Value) -> Value {
        let r = self.post(&format!("/work_items/{item}/{verb}"), t, b).await;
        self.ok(r, 200)
    }

    async fn events(&self, wo: &str) -> Vec<Ev> {
        sqlx::query_as(
            "SELECT kind, work_item_id::text, actor_kind, target_station_id, detail FROM history_events \
             WHERE work_order_id = $1 ORDER BY seq",
        )
        .bind(wo.parse::<Uuid>().unwrap())
        .fetch_all(&self.app.db.pool)
        .await
        .unwrap()
    }

    async fn of_kind(&self, wo: &str, kind: &str) -> Vec<Ev> {
        self.events(wo)
            .await
            .into_iter()
            .filter(|e| e.0 == kind)
            .collect()
    }
}

fn s(v: &Value) -> &str {
    v.as_str().unwrap()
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

#[tokio::test]
async fn wanted_follows_the_state_and_the_questions_the_supplier_waits_on() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let wo = c.submit(&fl).await;
    let wo_id = s(&wo["id"]);
    assert_eq!(wo["wanted"]["value"], "running");
    assert_eq!(wo["wanted"]["question_id"], Value::Null);
    assert!(wo["wanted"]["since"].is_string());
    assert_eq!(wo["actual"], Value::Null);

    let kid = c.child(&fl, wo_id).await;
    let id = s(&kid["id"]);
    let imp = fl.w("impl-manager");
    assert_eq!(kid["wanted"]["value"], "running");
    assert!(
        c.of_kind(wo_id, "wanted_changed").await.is_empty(),
        "a new item is wanted running without an event"
    );

    let kid = c
        .act(id, "commit", imp, json!({"understanding": "u"}))
        .await;
    assert_eq!(kid["wanted"]["value"], "running", "commit changes nothing");
    let r = c
        .post(
            &format!("/work_items/{id}/questions"),
            imp,
            json!({"text": "no wait", "wait": false}),
        )
        .await;
    c.ok(r, 201);
    assert_eq!(c.item(id).await["wanted"]["value"], "running");
    assert!(c.of_kind(wo_id, "wanted_changed").await.is_empty());

    let r = c
        .post(
            &format!("/work_items/{id}/questions"),
            imp,
            json!({"text": "which?", "wait": true}),
        )
        .await;
    let q = c.ok(r, 201);
    let q_id = s(&q["id"]);
    let kid = c.item(id).await;
    assert_eq!(kid["wanted"]["value"], "idle");
    assert_eq!(kid["wanted"]["question_id"], q_id);
    let ev = c.events(wo_id).await;
    let n = ev.len();
    assert_eq!(ev[n - 2].0, "question_asked");
    let (kind, item, actor, target, detail) = &ev[n - 1];
    assert_eq!(kind, "wanted_changed", "right after what changed it");
    assert_eq!(item, id);
    assert_eq!(actor, "system");
    assert_eq!(
        target.map(|t| t.to_string()).as_deref(),
        Some(fl.s("impl-manager"))
    );
    assert_eq!(
        detail,
        &json!({"old": "running", "new": "idle", "question_id": q_id, "old_reason": null,
               "reason": "question", "reason_text": null})
    );

    let r = c
        .call(
            Method::PATCH,
            &format!("/questions/{q_id}"),
            fl.w("manager"),
            Some(json!({"answer": "that one"})),
        )
        .await;
    c.ok(r, 200);
    let kid = c.item(id).await;
    assert_eq!(kid["wanted"]["value"], "running");
    assert_eq!(kid["wanted"]["question_id"], Value::Null);

    c.act(id, "return", imp, json!({"result": "done"})).await;
    assert_eq!(c.item(id).await["wanted"]["value"], "idle");
    c.act(id, "accept", fl.w("manager"), json!({})).await;
    assert_eq!(c.item(id).await["wanted"]["value"], "stopped");

    let changes: Vec<Value> = c
        .of_kind(wo_id, "wanted_changed")
        .await
        .into_iter()
        .map(|e| json!([e.4["old"], e.4["new"]]))
        .collect();
    assert_eq!(
        changes,
        vec![
            json!(["running", "idle"]),
            json!(["idle", "running"]),
            json!(["running", "idle"]),
            json!(["idle", "stopped"]),
        ]
    );
}

#[tokio::test]
async fn cancel_and_pause_change_wanted_of_every_item_they_change() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let wo = c.submit(&fl).await;
    let wo_id = s(&wo["id"]);
    let kid = c.child(&fl, wo_id).await;
    let id = s(&kid["id"]);
    let imp = fl.w("impl-manager");
    c.act(id, "commit", imp, json!({"understanding": "u"}))
        .await;
    let r = c
        .post(
            "/spend_reports",
            imp,
            json!({"work_item_id": id, "amount_nano": "1000"}),
        )
        .await;
    c.ok(r, 201);
    let kid = c.item(id).await;
    assert_eq!(kid["state"], "paused");
    assert_eq!(kid["wanted"]["value"], "idle");

    c.act(wo_id, "cancel", &c.member, json!({})).await;
    for i in [wo_id, id] {
        assert_eq!(c.item(i).await["wanted"]["value"], "stopped", "{i}");
    }
    let stopped: Vec<String> = c
        .of_kind(wo_id, "wanted_changed")
        .await
        .into_iter()
        .filter(|e| e.4["new"] == "stopped")
        .map(|e| e.1)
        .collect();
    assert_eq!(stopped.len(), 2);
    assert!(stopped.contains(&wo_id.to_owned()) && stopped.contains(&id.to_owned()));
}

#[tokio::test]
async fn actual_is_reported_by_the_supplying_station_and_changes_are_in_history() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let wo = c.submit(&fl).await;
    let id = s(&wo["id"]);
    let mgr = fl.w("manager");

    let r = c
        .report(
            id,
            mgr,
            json!({"value": "waiting", "waiting_for": "worker", "reason": "no free worker"}),
        )
        .await;
    let item = c.ok(r, 200);
    assert_eq!(item["actual"]["value"], "waiting");
    assert_eq!(item["actual"]["waiting_for"], "worker");
    assert_eq!(item["actual"]["reason"], "no free worker");
    assert!(item["actual"]["since"].is_string());
    let ev = c.events(id).await;
    let (kind, _, actor, _, detail) = ev.last().unwrap();
    assert_eq!(kind, "actual_changed");
    assert_eq!(actor, "service_account");
    assert_eq!(
        detail,
        &json!({"old": null, "new": "waiting", "waiting_for": "worker", "reason": "no free worker"})
    );
    let n = ev.len();
    let since = item["actual"]["since"].clone();

    let r = c
        .report(
            id,
            mgr,
            json!({"value": "waiting", "waiting_for": "worker", "reason": "no free worker"}),
        )
        .await;
    let again = c.ok(r, 200);
    assert_eq!(
        again["actual"]["since"], since,
        "the same report changes nothing"
    );
    assert_eq!(c.events(id).await.len(), n, "and writes no event");

    let r = c.report(id, mgr, json!({"value": "running"})).await;
    let item = c.ok(r, 200);
    assert_eq!(item["actual"]["value"], "running");
    assert_eq!(item["actual"]["waiting_for"], Value::Null);
    assert_eq!(item["actual"]["reason"], Value::Null);
    assert_eq!(
        c.events(id).await.last().unwrap().4,
        json!({"old": "waiting", "new": "running", "waiting_for": null, "reason": null})
    );
    assert_eq!(
        item["wanted"]["value"], "running",
        "actual never sets wanted"
    );
    assert_eq!(item["state"], "in_handoff", "nor the State");

    field(
        &c.report(id, mgr, json!({"value": "waiting"})).await,
        "/waiting_for",
        "required",
    );
    field(
        &c.report(id, mgr, json!({"value": "idle", "waiting_for": "x"}))
            .await,
        "/waiting_for",
        "not_allowed",
    );
    field(
        &c.report(id, mgr, json!({"value": "bogus"})).await,
        "/value",
        "invalid_format",
    );
    field(
        &c.report(
            id,
            mgr,
            json!({"value": "waiting", "waiting_for": "w".repeat(201)}),
        )
        .await,
        "/waiting_for",
        "too_long",
    );
    let r = c
        .report(id, mgr, json!({"value": "running", "extra": 1}))
        .await;
    assert_eq!(r.status, 422, "{}", String::from_utf8_lossy(&r.body));

    problem(
        &c.report(id, &c.member, json!({"value": "idle"})).await,
        403,
        "forbidden",
    );
    problem(
        &c.report(id, &c.admin, json!({"value": "idle"})).await,
        403,
        "forbidden",
    );
    let reader = c.worker(fl.s("manager"), &[Scope::Read]).await;
    problem(
        &c.report(id, &reader, json!({"value": "idle"})).await,
        403,
        "forbidden",
    );
    problem(
        &c.report(id, fl.w("build"), json!({"value": "idle"})).await,
        404,
        "not_found",
    );
}

#[tokio::test]
async fn actual_is_recorded_whatever_the_state() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let wo = c.submit(&fl).await;
    let id = s(&wo["id"]);
    c.act(id, "cancel", &c.member, json!({})).await;
    let r = c
        .report(
            id,
            fl.w("manager"),
            json!({"value": "crashed", "reason": "out of memory"}),
        )
        .await;
    let item = c.ok(r, 200);
    assert_eq!(item["state"], "cancelled");
    assert_eq!(item["wanted"]["value"], "stopped");
    assert_eq!(item["actual"]["value"], "crashed");
    assert_eq!(item["actual"]["reason"], "out of memory");
    let r = c
        .report(id, fl.w("manager"), json!({"value": "stopped"}))
        .await;
    assert_eq!(c.ok(r, 200)["actual"]["value"], "stopped");
    let kinds: Vec<String> = c.events(id).await.into_iter().map(|e| e.0).collect();
    assert_eq!(
        kinds,
        [
            "submitted",
            "cancelled",
            "wanted_changed",
            "actual_changed",
            "actual_changed"
        ]
    );
    let r = c
        .get(
            &format!("/work_orders/{id}/history?kind=wanted_changed&kind=actual_changed"),
            &c.admin,
        )
        .await;
    assert_eq!(c.ok(r, 200)["data"].as_array().unwrap().len(), 3);
}

#[tokio::test]
async fn actual_value_idle_is_the_old_name_of_suspended() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let id = s(&c.submit(&fl).await["id"]).to_owned();
    let mgr = fl.w("manager");

    let item = c.ok(c.report(&id, mgr, json!({"value": "idle"})).await, 200);
    assert_eq!(item["actual"]["value"], "suspended", "stored as suspended");
    let ev = c.events(&id).await;
    assert_eq!(ev.last().unwrap().4["new"], "suspended");
    let n = ev.len();
    let since = item["actual"]["since"].clone();
    let again = c.ok(c.report(&id, mgr, json!({"value": "suspended"})).await, 200);
    assert_eq!(
        again["actual"]["since"], since,
        "idle and suspended are the same report"
    );
    assert_eq!(c.events(&id).await.len(), n);
    let again = c.ok(c.report(&id, mgr, json!({"value": "idle"})).await, 200);
    assert_eq!(again["actual"]["since"], since);
    assert_eq!(c.events(&id).await.len(), n);
    let r = c.get(&format!("/work_items/{id}"), &c.admin).await;
    assert_eq!(
        c.ok(r, 200)["actual"]["value"],
        "suspended",
        "and read back as suspended"
    );
}

#[tokio::test]
async fn actual_carries_crashes_and_run() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let id = s(&c.submit(&fl).await["id"]).to_owned();
    let mgr = fl.w("manager");

    let r = c.report(&id, mgr, json!({"value": "running"})).await;
    let item = c.ok(r, 200);
    assert_eq!(item["actual"]["crashes"], 0);
    assert_eq!(item["actual"]["run"], 0);
    assert_eq!(c.events(&id).await.last().unwrap().4.get("run"), None);

    let r = c
        .report(
            &id,
            mgr,
            json!({"value": "crashed", "reason": "oom", "crashes": 2, "run": 3}),
        )
        .await;
    let item = c.ok(r, 200);
    assert_eq!(item["actual"]["crashes"], 2);
    assert_eq!(item["actual"]["run"], 3);
    let detail = c.events(&id).await.last().unwrap().4.clone();
    assert_eq!(detail["crashes"], 2);
    assert_eq!(detail["run"], 3);

    let r = c.report(&id, mgr, json!({"value": "suspended"})).await;
    let item = c.ok(r, 200);
    assert_eq!(item["actual"]["crashes"], 2, "left as it was when not sent");
    assert_eq!(item["actual"]["run"], 3);

    let n = c.events(&id).await.len();
    let r = c
        .report(
            &id,
            mgr,
            json!({"value": "suspended", "crashes": 2, "run": 3}),
        )
        .await;
    c.ok(r, 200);
    assert_eq!(
        c.events(&id).await.len(),
        n,
        "the same report again, with crashes and run: no event"
    );
    let r = c
        .report(&id, mgr, json!({"value": "suspended", "run": 4}))
        .await;
    assert_eq!(c.ok(r, 200)["actual"]["run"], 4);
    assert_eq!(
        c.events(&id).await.len(),
        n + 1,
        "a new run alone is a change"
    );
    let r = c
        .report(&id, mgr, json!({"value": "running", "crashes": 0}))
        .await;
    assert_eq!(c.ok(r, 200)["actual"]["crashes"], 0);

    for (b, pointer) in [
        (json!({"value": "running", "crashes": -1}), "/crashes"),
        (json!({"value": "running", "run": -1}), "/run"),
        (json!({"value": "running", "run": 4_000_000_000i64}), "/run"),
    ] {
        field(&c.report(&id, mgr, b).await, pointer, "out_of_range");
    }
}

#[tokio::test]
async fn session_is_reported_by_the_supplying_station_only() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let id = s(&c.submit(&fl).await["id"]).to_owned();
    let body = json!({"status": "working", "turn": 1});

    let item = c.ok(c.session(&id, fl.w("manager"), body.clone()).await, 200);
    assert_eq!(item["session"]["status"], "working");

    for t in [&c.member, &c.admin] {
        problem(&c.session(&id, t, body.clone()).await, 403, "forbidden");
    }
    let reader = c.worker(fl.s("manager"), &[Scope::Read]).await;
    problem(
        &c.session(&id, &reader, body.clone()).await,
        403,
        "forbidden",
    );
    problem(
        &c.session(&id, fl.w("build"), body.clone()).await,
        404,
        "not_found",
    );
    // a child: its supplier reports, its customer (the Work Order's Station) may not
    let kid = c.child(&fl, &id).await;
    let kid_id = s(&kid["id"]);
    problem(
        &c.session(kid_id, fl.w("manager"), body.clone()).await,
        403,
        "forbidden",
    );
    let item = c.ok(
        c.session(kid_id, fl.w("impl-manager"), body.clone()).await,
        200,
    );
    assert_eq!(item["session"]["status"], "working");
    let r = c
        .app
        .request(
            Method::PUT,
            &format!("/rest/v1/work_items/{id}/session"),
            &[
                ("content-type", "application/json"),
                ("idempotency-key", "x"),
            ],
            Some(&body.to_string()),
        )
        .await;
    assert_eq!(r.status, 401);
}

#[tokio::test]
async fn session_status_has_the_fields_it_requires_and_forbids() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let id = s(&c.submit(&fl).await["id"]).to_owned();
    let w = fl.w("manager");
    let until = "2026-11-26T14:05:01Z";

    let cases = [
        json!({"status": "working", "turn": 8}),
        json!({"status": "idle"}),
        json!({"status": "idle", "reason": "nothing pending"}),
        json!({"status": "waiting", "waiting_for": "model_account", "until": until, "reason": "usage limit", "turn": 7}),
        json!({"status": "waiting", "waiting_for": "child"}),
        json!({"status": "retrying", "until": until, "reason": "Internal error", "retry": 1, "retries": 2, "turn": 7}),
        json!({"status": "retrying", "until": until, "retry": 2, "retries": 2}),
        json!({"status": "gave_up", "reason": "turn 7 failed 3 times", "turn": 7}),
    ];
    for b in &cases {
        let item = c.ok(c.session(&id, w, b.clone()).await, 200);
        assert_eq!(item["session"]["status"], b["status"], "{b}");
        assert_eq!(item["state"], "in_handoff", "a report changes no State");
        // only a give-up changes wanted: it holds the item (ADR-0023)
        let want = if b["status"] == "gave_up" {
            "idle"
        } else {
            "running"
        };
        assert_eq!(item["wanted"]["value"], want, "wanted: {b}");
    }
    let item = c.ok(c.session(&id, w, cases[3].clone()).await, 200);
    assert_eq!(item["session"]["waiting_for"], "model_account");
    assert_eq!(item["session"]["until"], "2026-11-26T14:05:01.000000Z");
    assert_eq!(item["session"]["reason"], "usage limit");
    assert_eq!(item["session"]["turn"], 7);
    assert_eq!(item["session"]["retry"], Value::Null);
    assert!(item["session"]["since"].is_string());

    let long = "w".repeat(201);
    let longer = "r".repeat(2001);
    let bad: Vec<(Value, &str, &str)> = vec![
        (json!({"status": "bogus"}), "/status", "invalid_format"),
        (
            json!({"status": "working", "waiting_for": "x"}),
            "/waiting_for",
            "not_allowed",
        ),
        (
            json!({"status": "working", "until": until}),
            "/until",
            "not_allowed",
        ),
        (
            json!({"status": "working", "reason": "r"}),
            "/reason",
            "not_allowed",
        ),
        (
            json!({"status": "working", "retry": 1, "retries": 2}),
            "/retry",
            "not_allowed",
        ),
        (
            json!({"status": "idle", "waiting_for": "x"}),
            "/waiting_for",
            "not_allowed",
        ),
        (
            json!({"status": "idle", "until": until}),
            "/until",
            "not_allowed",
        ),
        (
            json!({"status": "idle", "retries": 2}),
            "/retries",
            "not_allowed",
        ),
        (json!({"status": "waiting"}), "/waiting_for", "required"),
        (
            json!({"status": "waiting", "waiting_for": long}),
            "/waiting_for",
            "too_long",
        ),
        (
            json!({"status": "waiting", "waiting_for": "x", "retry": 1, "retries": 1}),
            "/retry",
            "not_allowed",
        ),
        (
            json!({"status": "waiting", "waiting_for": "x", "until": "tomorrow"}),
            "/until",
            "invalid_format",
        ),
        (
            json!({"status": "retrying", "retry": 1, "retries": 2}),
            "/until",
            "required",
        ),
        (
            json!({"status": "retrying", "until": until, "retries": 2}),
            "/retry",
            "required",
        ),
        (
            json!({"status": "retrying", "until": until, "retry": 1}),
            "/retries",
            "required",
        ),
        (
            json!({"status": "retrying", "until": until, "retry": 3, "retries": 2}),
            "/retries",
            "out_of_range",
        ),
        (
            json!({"status": "retrying", "until": until, "retry": 0, "retries": 2}),
            "/retry",
            "out_of_range",
        ),
        (
            json!({"status": "retrying", "until": until, "retry": 1, "retries": 2, "waiting_for": "x"}),
            "/waiting_for",
            "not_allowed",
        ),
        (json!({"status": "gave_up"}), "/reason", "required"),
        (
            json!({"status": "gave_up", "reason": ""}),
            "/reason",
            "required",
        ),
        (
            json!({"status": "gave_up", "reason": longer}),
            "/reason",
            "too_long",
        ),
        (
            json!({"status": "gave_up", "reason": "r", "until": until}),
            "/until",
            "not_allowed",
        ),
        (
            json!({"status": "gave_up", "reason": "r", "retry": 1, "retries": 1}),
            "/retry",
            "not_allowed",
        ),
        (
            json!({"status": "idle", "turn": 0}),
            "/turn",
            "out_of_range",
        ),
        (json!({"status": "idle", "run": -1}), "/run", "out_of_range"),
    ];
    for (b, pointer, code) in bad {
        let r = c.session(&id, w, b.clone()).await;
        let j = problem(&r, 422, "invalid_field");
        let hit = j["errors"]
            .as_array()
            .unwrap()
            .iter()
            .find(|e| e["pointer"] == pointer)
            .unwrap_or_else(|| panic!("{b}: no error at {pointer}: {j}"));
        assert_eq!(hit["code"], code, "{b}: {j}");
    }
    let r = c
        .session(&id, w, json!({"status": "idle", "extra": 1}))
        .await;
    assert_eq!(r.status, 422, "an unknown field is refused as for actual");
    assert_eq!(c.session(&id, w, json!({})).await.status, 422);

    assert_eq!(
        c.item(&id).await["session"]["status"],
        "waiting",
        "none of the refused reports changed anything"
    );
    let r = c
        .session(
            &id,
            w,
            json!({"status": "waiting", "waiting_for": "x", "until": "2001-01-01T00:00:00Z"}),
        )
        .await;
    assert_eq!(
        c.ok(r, 200)["session"]["until"],
        "2001-01-01T00:00:00.000000Z",
        "a time in the past is accepted as given"
    );
}

#[tokio::test]
async fn session_changes_are_events_in_order_and_the_same_report_is_not_one() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let id = s(&c.submit(&fl).await["id"]).to_owned();
    let w = fl.w("manager");
    let until = "2026-11-26T14:05:01Z";

    let first = c.ok(
        c.session(&id, w, json!({"status": "working", "turn": 7, "run": 4}))
            .await,
        200,
    );
    let ev = c.events(&id).await;
    let (kind, item, actor, _, detail) = ev.last().unwrap();
    assert_eq!(kind, "session_changed");
    assert_eq!(item, &id);
    assert_eq!(actor, "service_account");
    assert_eq!(
        detail,
        &json!({"old": null, "new": "working", "waiting_for": null, "until": null, "reason": null,
                "retry": null, "retries": null, "turn": 7, "run": 4})
    );
    let n = ev.len();

    let again = c.ok(
        c.session(&id, w, json!({"status": "working", "turn": 7, "run": 4}))
            .await,
        200,
    );
    assert_eq!(
        again["session"], first["session"],
        "the same report keeps since"
    );
    assert_eq!(c.events(&id).await.len(), n, "and writes no event");
    let next_turn = c.ok(
        c.session(&id, w, json!({"status": "working", "turn": 8, "run": 4}))
            .await,
        200,
    );
    assert_eq!(
        c.events(&id).await.len(),
        n + 1,
        "working after working with another turn is a change"
    );
    assert_ne!(next_turn["session"]["since"], first["session"]["since"]);
    c.ok(
        c.session(&id, w, json!({"status": "working", "turn": 8, "run": 5}))
            .await,
        200,
    );
    assert_eq!(
        c.events(&id).await.len(),
        n + 2,
        "a new run alone is a change"
    );

    let waiting = c.ok(
        c.session(
            &id,
            w,
            json!({"status": "waiting", "waiting_for": "model_account", "until": until,
                   "reason": "limit", "turn": 8, "run": 5}),
        )
        .await,
        200,
    );
    assert_eq!(
        c.events(&id).await.last().unwrap().4,
        json!({"old": "working", "new": "waiting", "waiting_for": "model_account",
               "until": "2026-11-26T14:05:01.000000Z", "reason": "limit", "retry": null, "retries": null,
               "turn": 8, "run": 5})
    );
    let at: String = sqlx::query_scalar(
        "SELECT to_char(at AT TIME ZONE 'UTC', 'YYYY-MM-DD\"T\"HH24:MI:SS.US\"Z\"') FROM history_events \
         WHERE work_item_id = $1 AND kind = 'session_changed' ORDER BY seq DESC LIMIT 1",
    )
    .bind(id.parse::<Uuid>().unwrap())
    .fetch_one(&c.app.db.pool)
    .await
    .unwrap();
    assert_eq!(
        waiting["session"]["since"], at,
        "the event's time is the new since"
    );

    c.ok(c.report(&id, w, json!({"value": "suspended"})).await, 200);
    c.ok(
        c.session(
            &id,
            w,
            json!({"status": "gave_up", "reason": "no more", "turn": 9, "run": 5}),
        )
        .await,
        200,
    );
    let kinds: Vec<String> = c.events(&id).await.into_iter().map(|e| e.0).collect();
    assert_eq!(
        kinds,
        [
            "submitted",
            "session_changed",
            "session_changed",
            "session_changed",
            "session_changed",
            "actual_changed",
            "session_changed",
            "wanted_changed"
        ],
        "the events keep the order of the calls, the give-up holds the item"
    );
    let seqs: Vec<i64> =
        sqlx::query_scalar("SELECT seq FROM history_events WHERE work_order_id = $1 ORDER BY seq")
            .bind(id.parse::<Uuid>().unwrap())
            .fetch_all(&c.app.db.pool)
            .await
            .unwrap();
    assert!(seqs.windows(2).all(|p| p[0] < p[1]));

    let r = c
        .get(
            &format!("/work_orders/{id}/history?kind=session_changed"),
            &c.admin,
        )
        .await;
    let data = c.ok(r, 200)["data"].clone();
    assert_eq!(data.as_array().unwrap().len(), 5);
    assert!(
        data.as_array()
            .unwrap()
            .iter()
            .all(|e| e["kind"] == "session_changed")
    );
    let r = c
        .get(
            &format!("/work_orders/{id}/history?kind=session_changed&kind=actual_changed"),
            &c.admin,
        )
        .await;
    assert_eq!(c.ok(r, 200)["data"].as_array().unwrap().len(), 6);
}

#[tokio::test]
async fn a_session_report_for_an_older_run_is_refused() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let id = s(&c.submit(&fl).await["id"]).to_owned();
    let w = fl.w("manager");

    c.ok(
        c.report(&id, w, json!({"value": "running", "run": 2}))
            .await,
        200,
    );
    let r = c
        .session(&id, w, json!({"status": "working", "turn": 1, "run": 1}))
        .await;
    problem(&r, 409, "conflict");
    assert_eq!(
        c.item(&id).await["session"],
        Value::Null,
        "a stale report stores nothing"
    );
    assert_eq!(c.events(&id).await.len(), 2, "and writes no event");

    let r = c
        .session(&id, w, json!({"status": "working", "turn": 1, "run": 2}))
        .await;
    assert_eq!(c.ok(r, 200)["session"]["run"], 2);
    let r = c.session(&id, w, json!({"status": "idle", "run": 3})).await;
    assert_eq!(
        c.ok(r, 200)["session"]["run"],
        3,
        "a newer run is taken: the operator's report may be behind"
    );
    problem(
        &c.session(&id, w, json!({"status": "idle"})).await,
        409,
        "conflict",
    );
    assert_eq!(
        c.item(&id).await["session"]["run"],
        3,
        "a report with no run cannot replace one that has a run"
    );

    c.ok(
        c.report(&id, w, json!({"value": "running", "run": 4}))
            .await,
        200,
    );
    problem(
        &c.session(&id, w, json!({"status": "idle", "run": 3})).await,
        409,
        "conflict",
    );
    c.ok(
        c.session(&id, w, json!({"status": "idle", "run": 4})).await,
        200,
    );
    field(
        &c.session(&id, w, json!({"status": "gave_up", "run": 1}))
            .await,
        "/reason",
        "required",
    );
}

#[tokio::test]
async fn a_run_is_never_lowered_and_a_missing_run_only_fills_a_missing_one() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let id = s(&c.submit(&fl).await["id"]).to_owned();
    let w = fl.w("manager");

    // a session without a run is taken while none is stored, then once a run is stored it is refused
    c.ok(c.session(&id, w, json!({"status": "idle"})).await, 200);
    c.ok(
        c.session(&id, w, json!({"status": "working", "run": 1}))
            .await,
        200,
    );
    let n = c.events(&id).await.len();
    problem(
        &c.session(&id, w, json!({"status": "idle"})).await,
        409,
        "conflict",
    );
    problem(
        &c.session(&id, w, json!({"status": "working"})).await,
        409,
        "conflict",
    );
    assert_eq!(c.item(&id).await["session"]["status"], "working");
    assert_eq!(c.item(&id).await["session"]["run"], 1);
    assert_eq!(c.events(&id).await.len(), n);

    // actual.run is never lowered; an equal one is fine
    c.ok(
        c.report(&id, w, json!({"value": "running", "run": 5}))
            .await,
        200,
    );
    problem(
        &c.report(&id, w, json!({"value": "suspended", "run": 4}))
            .await,
        409,
        "conflict",
    );
    let item = c.item(&id).await;
    assert_eq!(item["actual"]["run"], 5);
    assert_eq!(
        item["actual"]["value"], "running",
        "a refused report stores nothing"
    );
    let n = c.events(&id).await.len();
    c.ok(
        c.report(&id, w, json!({"value": "suspended", "run": 5}))
            .await,
        200,
    );
    assert_eq!(c.events(&id).await.len(), n + 1);
    // so a stale session report still meets the 409
    problem(
        &c.session(&id, w, json!({"status": "idle", "run": 4})).await,
        409,
        "conflict",
    );
}

// ---------------------------------------------------------------- holds and retry (ADR-0023)

impl Ctx {
    /// A child of a fresh Work Order, committed (`in_work`), whose runner gave up: held.
    async fn held_child(&self, fl: &Floor) -> (String, String) {
        let wo = self.submit(fl).await;
        let wo_id = s(&wo["id"]).to_owned();
        let id = s(&self.child(fl, &wo_id).await["id"]).to_owned();
        let imp = fl.w("impl-manager");
        self.act(&id, "commit", imp, json!({"understanding": "u"}))
            .await;
        self.gave_up(&id, imp, "turn 7 failed 3 times: Internal error")
            .await;
        (wo_id, id)
    }

    async fn gave_up(&self, id: &str, t: &str, reason: &str) -> Value {
        let r = self
            .session(
                id,
                t,
                json!({"status": "gave_up", "reason": reason, "turn": 7}),
            )
            .await;
        self.ok(r, 200)
    }

    async fn retry(&self, id: &str, t: &str) -> Reply {
        self.call(Method::POST, &format!("/work_items/{id}/retry"), t, None)
            .await
    }

    async fn wanted(&self, id: &str) -> (String, Option<String>) {
        let w = self.item(id).await["wanted"].clone();
        (
            s(&w["value"]).to_owned(),
            w["reason"].as_str().map(str::to_owned),
        )
    }
}

fn held(v: &str, r: &str) -> (String, Option<String>) {
    (v.to_owned(), Some(r.to_owned()))
}

#[tokio::test]
async fn a_session_that_gave_up_holds_the_item_with_the_reason() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let wo = c.submit(&fl).await;
    let wo_id = s(&wo["id"]);
    let id = s(&c.child(&fl, wo_id).await["id"]).to_owned();
    let imp = fl.w("impl-manager");
    c.act(&id, "commit", imp, json!({"understanding": "u"}))
        .await;
    assert_eq!(c.wanted(&id).await, ("running".into(), None));
    for st in ["working", "idle"] {
        c.ok(c.session(&id, imp, json!({"status": st})).await, 200);
        assert_eq!(c.wanted(&id).await.0, "running", "{st}");
    }

    let item = c
        .gave_up(&id, imp, "turn 7 failed 3 times: Internal error")
        .await;
    assert_eq!(item["wanted"]["value"], "idle");
    assert_eq!(item["wanted"]["reason"], "held_gave_up");
    assert_eq!(
        item["wanted"]["detail"],
        "turn 7 failed 3 times: Internal error"
    );
    assert_eq!(item["wanted"]["question_id"], Value::Null);
    let ev = c.events(wo_id).await;
    let n = ev.len();
    assert_eq!(ev[n - 2].0, "session_changed");
    let (kind, _, actor, _, detail) = &ev[n - 1];
    assert_eq!(
        (kind.as_str(), actor.as_str()),
        ("wanted_changed", "system")
    );
    assert_eq!(detail["old"], "running");
    assert_eq!(detail["new"], "idle");
    assert_eq!(detail["reason"], "held_gave_up");
    assert_eq!(
        detail["reason_text"],
        "turn 7 failed 3 times: Internal error"
    );

    // a running item has no hold to show
    assert_eq!(c.item(wo_id).await["wanted"]["reason"], Value::Null);
    assert_eq!(c.item(wo_id).await["wanted"]["detail"], Value::Null);
}

#[tokio::test]
async fn the_reasons_say_what_an_idle_item_waits_on() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let wo_id = s(&c.submit(&fl).await["id"]).to_owned();
    let id = s(&c.child(&fl, &wo_id).await["id"]).to_owned();
    let imp = fl.w("impl-manager");
    c.act(&id, "commit", imp, json!({"understanding": "u"}))
        .await;
    let r = c
        .post(
            &format!("/work_items/{id}/questions"),
            imp,
            json!({"text": "which?", "wait": true}),
        )
        .await;
    c.ok(r, 201);
    assert_eq!(c.wanted(&id).await, held("idle", "question"));
    let q = c.item(&id).await["wanted"]["question_id"].clone();
    let r = c
        .call(
            Method::PATCH,
            &format!("/questions/{}", s(&q)),
            fl.w("manager"),
            Some(json!({"answer": "that one"})),
        )
        .await;
    c.ok(r, 200);
    c.act(&id, "return", imp, json!({"result": "done"})).await;
    assert_eq!(c.wanted(&id).await, held("idle", "customer"));
    c.act(&id, "reject", fl.w("manager"), json!({"reason": "again"}))
        .await;
    assert_eq!(c.wanted(&id).await, ("running".into(), None));
    let r = c
        .post(
            "/spend_reports",
            imp,
            json!({"work_item_id": id, "amount_nano": "1000"}),
        )
        .await;
    c.ok(r, 201);
    assert_eq!(c.wanted(&id).await, held("idle", "budget"));
    c.act(&wo_id, "cancel", &c.member, json!({})).await;
    assert_eq!(c.wanted(&id).await, ("stopped".into(), None));
}

#[tokio::test]
async fn nothing_but_an_explicit_act_clears_a_hold() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let (wo_id, id) = c.held_child(&fl).await;
    let imp = fl.w("impl-manager");
    let mgr = fl.w("manager");
    let h = held("idle", "held_gave_up");

    // an answered Question
    let r = c
        .post(
            &format!("/work_items/{id}/questions"),
            imp,
            json!({"text": "which?", "wait": true}),
        )
        .await;
    let q = c.ok(r, 201);
    assert_eq!(c.wanted(&id).await, h, "the hold comes before the Question");
    let r = c
        .call(
            Method::PATCH,
            &format!("/questions/{}", s(&q["id"])),
            mgr,
            Some(json!({"answer": "that one"})),
        )
        .await;
    c.ok(r, 200);
    assert_eq!(c.wanted(&id).await, h, "an answered Question");

    // a message to the supplier
    let r = c
        .post(
            &format!("/work_items/{id}/questions"),
            mgr,
            json!({"text": "any news?", "wait": false}),
        )
        .await;
    c.ok(r, 201);
    assert_eq!(c.wanted(&id).await, h, "a new message");

    // what the runner and the operator report next, of the same run or a new one
    for b in [
        json!({"status": "working", "turn": 8, "run": 0}),
        json!({"status": "idle", "run": 0}),
        json!({"status": "gave_up", "reason": "again", "run": 0}),
        json!({"status": "waiting", "waiting_for": "model_account", "run": 0}),
    ] {
        c.ok(c.session(&id, imp, b.clone()).await, 200);
        assert_eq!(c.wanted(&id).await, h, "{b}");
    }
    for b in [
        json!({"value": "running", "run": 1, "crashes": 0}),
        json!({"value": "suspended"}),
        json!({"value": "stopped"}),
    ] {
        c.ok(c.report(&id, imp, b.clone()).await, 200);
        assert_eq!(c.wanted(&id).await, h, "{b}");
    }
    c.ok(
        c.session(&id, imp, json!({"status": "working", "run": 1}))
            .await,
        200,
    );
    assert_eq!(c.wanted(&id).await, h, "a session report of the new run");

    // the Budget pausing and resuming the item
    let r = c
        .post(
            "/spend_reports",
            imp,
            json!({"work_item_id": id, "amount_nano": "1000"}),
        )
        .await;
    c.ok(r, 201);
    assert_eq!(c.item(&id).await["state"], "paused");
    assert_eq!(c.wanted(&id).await, held("idle", "budget"));
    let r = c
        .post(
            &format!("/work_items/{id}/budget_changes"),
            mgr,
            json!({"delta_nano": "1000"}),
        )
        .await;
    c.ok(r, 200);
    assert_eq!(c.item(&id).await["state"], "in_work");
    assert_eq!(c.wanted(&id).await, h, "paused and resumed");

    // the text still says why, from the first give-up
    assert_eq!(
        c.item(&id).await["wanted"]["detail"],
        "turn 7 failed 3 times: Internal error"
    );
    assert_eq!(c.of_kind(&wo_id, "retried").await.len(), 0);
}

#[tokio::test]
async fn retry_clears_a_hold_once_and_a_new_give_up_holds_again() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let (wo_id, id) = c.held_child(&fl).await;
    let imp = fl.w("impl-manager");
    let mgr = fl.w("manager");

    let r = c
        .post(
            &format!("/work_items/{id}/retry"),
            mgr,
            json!({"reason": "the model account is back"}),
        )
        .await;
    let item = c.ok(r, 200);
    assert_eq!(item["wanted"]["value"], "running");
    assert_eq!(item["wanted"]["reason"], Value::Null);
    assert_eq!(item["wanted"]["detail"], Value::Null);
    assert_eq!(item["session"]["status"], "gave_up", "the old report stays");
    let ev = c.events(&wo_id).await;
    let n = ev.len();
    assert_eq!(ev[n - 2].0, "retried");
    assert_eq!(ev[n - 2].1, id);
    assert_eq!(ev[n - 2].2, "service_account");
    assert_eq!(ev[n - 2].4["held"], "gave_up");
    assert_eq!(ev[n - 2].4["reason"], "the model account is back");
    assert_eq!(ev[n - 1].0, "wanted_changed");
    assert_eq!(ev[n - 1].4["new"], "running");
    assert_eq!(ev[n - 1].4["reason"], Value::Null);

    // not held any more: a second retry is refused, and the old report cannot hold it again
    problem(&c.retry(&id, mgr).await, 409, "conflict");
    for b in [
        json!({"value": "running", "run": 1}),
        json!({"value": "crashed", "reason": "exit 1", "crashes": 1}),
        json!({"value": "stopped"}),
    ] {
        c.ok(c.report(&id, imp, b).await, 200);
        assert_eq!(c.wanted(&id).await, ("running".into(), None));
    }
    c.ok(
        c.session(&id, imp, json!({"status": "working", "run": 1}))
            .await,
        200,
    );
    assert_eq!(c.wanted(&id).await.0, "running");

    // a new give-up holds again, with its own text
    let r = c
        .session(
            &id,
            imp,
            json!({"status": "gave_up", "reason": "turn 9 failed 3 times: boom", "run": 1}),
        )
        .await;
    c.ok(r, 200);
    let item = c.item(&id).await;
    assert_eq!(item["wanted"]["reason"], "held_gave_up");
    assert_eq!(item["wanted"]["detail"], "turn 9 failed 3 times: boom");
    c.ok(c.retry(&id, mgr).await, 200);
    assert_eq!(c.wanted(&id).await.0, "running");
    assert_eq!(c.of_kind(&wo_id, "retried").await.len(), 2);
}

#[tokio::test]
async fn three_crashes_in_a_row_hold_and_retry_makes_it_three_more() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let wo_id = s(&c.submit(&fl).await["id"]).to_owned();
    let id = s(&c.child(&fl, &wo_id).await["id"]).to_owned();
    let imp = fl.w("impl-manager");
    let mgr = fl.w("manager");
    c.act(&id, "commit", imp, json!({"understanding": "u"}))
        .await;
    let crash = |n: i64| json!({"value": "crashed", "reason": "oom", "crashes": n});
    for n in 1..=2 {
        c.ok(c.report(&id, imp, crash(n)).await, 200);
        assert_eq!(c.wanted(&id).await.0, "running", "{n} crashes");
    }
    let item = c.ok(c.report(&id, imp, crash(3)).await, 200);
    assert_eq!(item["wanted"]["reason"], "held_crashes");
    assert_eq!(item["wanted"]["detail"], "crashed 3 times in a row: oom");
    // the operator reporting the actor away, or the count back at 0, does not release it
    c.ok(c.report(&id, imp, json!({"value": "stopped"})).await, 200);
    assert_eq!(c.wanted(&id).await, held("idle", "held_crashes"));
    c.ok(
        c.report(
            &id,
            imp,
            json!({"value": "running", "run": 1, "crashes": 0}),
        )
        .await,
        200,
    );
    assert_eq!(c.wanted(&id).await, held("idle", "held_crashes"));

    c.ok(c.retry(&id, mgr).await, 200);
    assert_eq!(c.wanted(&id).await.0, "running");
    // the count was reset to 0 before the act: three more from 0
    for n in 1..=2 {
        c.ok(c.report(&id, imp, crash(n)).await, 200);
        assert_eq!(c.wanted(&id).await.0, "running", "{n} more crashes");
    }
    let item = c.ok(c.report(&id, imp, crash(3)).await, 200);
    assert_eq!(item["wanted"]["reason"], "held_crashes");
    c.ok(c.retry(&id, mgr).await, 200);

    // the count at the act (3) is the base: three more are needed from there
    for n in 4..=5 {
        c.ok(c.report(&id, imp, crash(n)).await, 200);
        assert_eq!(c.wanted(&id).await.0, "running", "crashes {n}");
    }
    c.ok(c.report(&id, imp, crash(6)).await, 200);
    assert_eq!(c.wanted(&id).await, held("idle", "held_crashes"));
    // and the operator resetting the count starts it afresh
    c.ok(c.retry(&id, mgr).await, 200);
    c.ok(
        c.report(&id, imp, json!({"value": "running", "crashes": 0}))
            .await,
        200,
    );
    for n in 1..=2 {
        c.ok(c.report(&id, imp, crash(n)).await, 200);
        assert_eq!(c.wanted(&id).await.0, "running", "after a reset, {n}");
    }
    c.ok(c.report(&id, imp, crash(3)).await, 200);
    assert_eq!(c.wanted(&id).await, held("idle", "held_crashes"));
}

#[tokio::test]
async fn amend_and_cancel_clear_a_hold() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let imp = fl.w("impl-manager");
    let mgr = fl.w("manager");

    let (_, id) = c.held_child(&fl).await;
    let r = c
        .post(
            &format!("/work_items/{id}/amend"),
            mgr,
            json!({"reply": "try a smaller step"}),
        )
        .await;
    let item = c.ok(r, 200);
    assert_eq!(item["state"], "in_handoff");
    assert_eq!(item["wanted"]["value"], "running");
    assert_eq!(item["wanted"]["reason"], Value::Null);
    problem(&c.retry(&id, mgr).await, 409, "conflict");
    // the old give-up does not hold it again
    c.ok(
        c.report(&id, imp, json!({"value": "running", "run": 1}))
            .await,
        200,
    );
    assert_eq!(c.wanted(&id).await.0, "running");

    let (_, id) = c.held_child(&fl).await;
    c.act(&id, "cancel", mgr, json!({})).await;
    assert_eq!(c.wanted(&id).await, ("stopped".into(), None));

    // held while in_handoff: retry is what is left (amend has no push back to reply to)
    let wo_id = s(&c.submit(&fl).await["id"]).to_owned();
    let id = s(&c.child(&fl, &wo_id).await["id"]).to_owned();
    c.gave_up(&id, imp, "never got going").await;
    assert_eq!(c.wanted(&id).await, held("idle", "held_gave_up"));
    c.ok(c.retry(&id, mgr).await, 200);
    assert_eq!(c.wanted(&id).await.0, "running");
}

#[tokio::test]
async fn who_may_retry_and_when() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let (wo_id, id) = c.held_child(&fl).await;
    let imp = fl.w("impl-manager");
    let mgr = fl.w("manager");
    let owner = mint_token(
        &c.app.db,
        &c.app.state.keys,
        Holder::User(c.owner),
        &ALL,
        None,
    )
    .await
    .secret;
    let viewer_id = insert_user_with(&c.app.db, "viewer", "active").await;
    let viewer = mint_token(
        &c.app.db,
        &c.app.state.keys,
        Holder::User(viewer_id),
        &ALL,
        None,
    )
    .await
    .secret;
    let read_only = c.worker(fl.s("manager"), &[Scope::Read]).await;
    let other = c.worker(fl.s("build"), &RW).await;

    // a child: its customer's Worker, and Owners
    for (who, t) in [
        ("the supplier", imp),
        ("another Station", other.as_str()),
        ("a read-only token of the customer", read_only.as_str()),
        ("a member", c.member.as_str()),
        ("an admin", c.admin.as_str()),
        ("a viewer", viewer.as_str()),
    ] {
        let r = c.retry(&id, t).await;
        assert!(
            r.status == 403 || r.status == 404,
            "{who}: {} {}",
            r.status,
            String::from_utf8_lossy(&r.body)
        );
        assert_eq!(c.wanted(&id).await, held("idle", "held_gave_up"), "{who}");
    }
    let item = c.ok(c.retry(&id, &owner).await, 200);
    assert_eq!(item["wanted"]["value"], "running");
    let ev = c.of_kind(&wo_id, "retried").await;
    assert_eq!(ev.len(), 1);
    assert_eq!(ev[0].2, "user", "the actor of the retry is the Owner");

    // a Work Order: its customer (a member or higher), not the Station that supplies it
    let wo = c.submit(&fl).await;
    let wid = s(&wo["id"]).to_owned();
    c.act(&wid, "commit", mgr, json!({"understanding": "u"}))
        .await;
    c.gave_up(&wid, mgr, "gave up on the order").await;
    let item = c.item(&wid).await;
    assert_eq!(item["wanted"]["reason"], "held_gave_up", "{item}");
    assert_eq!(item["wanted"]["detail"], "gave up on the order");
    for (who, t) in [("its supplier", mgr), ("a viewer", viewer.as_str())] {
        let r = c.retry(&wid, t).await;
        assert!(r.status == 403, "{who}: {}", r.status);
    }
    c.ok(c.retry(&wid, &c.member).await, 200);
    assert_eq!(c.wanted(&wid).await.0, "running");
    c.gave_up(&wid, mgr, "and again").await;
    c.ok(c.retry(&wid, &c.admin).await, 200);

    // not held: 409; a State where no agent runs: 409
    problem(&c.retry(&wid, &c.member).await, 409, "conflict");
    let wo_id = s(&c.submit(&fl).await["id"]).to_owned();
    let id = s(&c.child(&fl, &wo_id).await["id"]).to_owned();
    c.act(&id, "commit", imp, json!({"understanding": "u"}))
        .await;
    c.gave_up(&id, imp, "x").await;
    let r = c
        .post(
            "/spend_reports",
            imp,
            json!({"work_item_id": id, "amount_nano": "1000"}),
        )
        .await;
    c.ok(r, 201);
    assert_eq!(c.item(&id).await["state"], "paused");
    let j = problem(&c.retry(&id, mgr).await, 409, "invalid_state");
    let d = s(&j["detail"]);
    assert!(
        d.contains("amend") && d.contains("raise its budget"),
        "says what to do: {d}"
    );
    c.act(&wo_id, "cancel", &c.member, json!({})).await;
    problem(&c.retry(&id, mgr).await, 409, "invalid_state");
    assert_eq!(c.retry("not-an-id", mgr).await.status, 404);
}
