//! Whether runners respond (ADR-0026): the heartbeats of runners and of floor-services, and the sweep that finds a
//! silent runner, asks for a new run and holds the item after 3 in a row, but judges nobody while floor-services is
//! silent.

#![allow(dead_code)]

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

/// An infrastructure identity: a viewer Service Account and one token of it.
struct Infra {
    id: String,
    token: String,
}

impl Ctx {
    async fn new() -> Ctx {
        let app = TestApp::new().await;
        let owner = insert_user_with(&app.db, "owner", "active").await;
        let mut tokens = Vec::new();
        for role in ["admin", "member", "viewer"] {
            let id = insert_user_with(&app.db, role, "active").await;
            let t = mint_token(&app.db, &app.state.keys, Holder::User(id), &ALL, None).await;
            tokens.push(t.secret);
        }
        let [admin, member, viewer] = <[String; 3]>::try_from(tokens).unwrap();
        Ctx {
            app,
            counter: AtomicU32::new(0),
            owner,
            admin,
            member,
            viewer,
        }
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

    fn ok(&self, r: Reply, status: u16) -> Value {
        assert_eq!(r.status, status, "{}", String::from_utf8_lossy(&r.body));
        if r.body.is_empty() {
            Value::Null
        } else {
            r.json()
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

    /// A viewer Service Account made through the API, without a token yet.
    async fn account(&self, name: &str) -> String {
        let r = self
            .post(
                "/service_accounts",
                &self.admin,
                json!({"name": format!("{name}-{}", Uuid::now_v7()), "role": "viewer"}),
            )
            .await;
        s(&self.ok(r, 201)["id"]).to_owned()
    }

    async fn grant(&self, sa: &str, floor: &str, purpose: &str, t: &str) -> Reply {
        self.call(
            Method::PUT,
            &format!("/service_accounts/{sa}/floor_grants/{floor}"),
            t,
            Some(json!({"purpose": purpose})),
        )
        .await
    }

    async fn token(&self, sa: &str, scopes: &[&str]) -> Reply {
        self.post(
            &format!("/service_accounts/{sa}/api_tokens"),
            &self.admin,
            json!({"name": "t", "scopes": scopes}),
        )
        .await
    }

    /// A viewer Service Account granted `floor` for `purpose`, with a token of `read` and the purpose's scope.
    async fn infra(&self, floor: &str, purpose: &str) -> Infra {
        let id = self.account(purpose).await;
        self.ok(self.grant(&id, floor, purpose, &self.admin).await, 200);
        let scope = if purpose == "runs" {
            "runs:report"
        } else {
            "stations:serve"
        };
        let t = self.ok(self.token(&id, &["read", scope]).await, 201);
        Infra {
            id,
            token: s(&t["secret"]).to_owned(),
        }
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
        for (s, g) in [("manager", &top), ("impl-manager", &imp)] {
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
            rev,
            st,
            workers,
        }
    }

    /// A Work Order on `rev` (the Floor's Default when `None`).
    async fn submit(&self, fl: &Floor, rev: Option<&str>) -> Value {
        let mut b =
            json!({"floor_id": fl.id, "title": "T", "request": "R", "budget_nano": "1000000"});
        if let Some(r) = rev {
            b["floor_revision_id"] = json!(r);
        }
        self.ok(self.post("/work_orders", &self.member, b).await, 201)
    }

    async fn child(&self, fl: &Floor, parent: &str) -> Value {
        let b = json!({"parent_id": parent, "supplying_station_id": fl.s("impl-manager"), "title": "C", "request": "r", "budget_nano": "1000"});
        self.ok(self.post("/work_items", fl.w("manager"), b).await, 201)
    }

    /// A fork of the Floor's first Revision, with Workers for its Stations; the manager Station gets two profiles.
    async fn fork(&self, fl: &Floor) -> Floor {
        let a = &self.admin;
        let r = self
            .post("/floor_revisions", a, json!({"from_revision_id": fl.rev}))
            .await;
        let rev = s(&self.ok(r, 201)["id"]).to_owned();
        let list = self.ok(
            self.get(&format!("/stations?floor_revision_id={rev}"), a)
                .await,
            200,
        );
        let mut st = HashMap::new();
        for x in list["data"].as_array().unwrap() {
            let name: &'static str = match s(&x["name"]) {
                "manager" => "manager",
                "impl-manager" => "impl-manager",
                n => panic!("unexpected Station {n}"),
            };
            st.insert(name, s(&x["id"]).to_owned());
        }
        let profiles = json!([
            {"name": "fast", "harness": "codex", "model": "m", "when": "w"},
            {"name": "deep", "harness": "claude_code", "model": "m", "when": "w", "recommended": true},
        ]);
        let r = self
            .call(
                Method::PATCH,
                &format!("/stations/{}", st["manager"]),
                a,
                Some(json!({"profiles": profiles})),
            )
            .await;
        self.ok(r, 200);
        let mut workers = HashMap::new();
        for (n, id) in &st {
            workers.insert(*n, self.worker(id, &RW).await);
        }
        Floor {
            id: fl.id.clone(),
            rev,
            st,
            workers,
        }
    }

    async fn runs_page(&self, floor: &str, t: &str, query: &str) -> Reply {
        self.get(&format!("/floors/{floor}/runs{query}"), t).await
    }

    /// Every line of the Floor's runs list, walking pages of `limit`.
    async fn runs(&self, floor: &str, t: &str, limit: u32) -> Vec<Value> {
        let mut out = Vec::new();
        let mut after: Option<String> = None;
        loop {
            let q = match &after {
                None => format!("?limit={limit}"),
                Some(a) => format!("?limit={limit}&after={a}"),
            };
            let page = self.ok(self.runs_page(floor, t, &q).await, 200);
            out.extend(page["data"].as_array().unwrap().iter().cloned());
            match page["next_cursor"].as_str() {
                Some(n) => after = Some(n.to_owned()),
                None => return out,
            }
        }
    }

    async fn run_ids(&self, floor: &str, t: &str) -> Vec<String> {
        self.runs(floor, t, 50)
            .await
            .iter()
            .map(|l| s(&l["work_item_id"]).to_owned())
            .collect()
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

// ---------------------------------------------------------------- heartbeats and the sweep
use matara::{
    app::{
        jobs::spawn_responding_sweep,
        responding::{judge_one, sweep},
    },
    domain::responding::{self as rule, Times, Verdict},
    store::responding as heard,
};
use time::{Duration, OffsetDateTime};

fn id(s: &str) -> Uuid {
    s.parse().unwrap()
}

impl Ctx {
    async fn put(&self, p: &str, t: &str, b: Value) -> Reply {
        self.call(Method::PUT, p, t, Some(b)).await
    }

    /// floor-services' heartbeat for `floor`, listing `runners` (`[{work_item_id, run?}]`), with no
    /// Idempotency-Key.
    async fn beat(&self, floor: &str, t: &str, runners: Value) -> Reply {
        let auth = format!("Bearer {t}");
        let h = [
            ("authorization", auth.as_str()),
            ("content-type", "application/json"),
        ];
        let b = json!({"runners": runners}).to_string();
        self.app
            .request(
                Method::PUT,
                &format!("/rest/v1/floors/{floor}/heartbeat"),
                &h,
                Some(&b),
            )
            .await
    }

    async fn item(&self, id: &str) -> Value {
        self.ok(
            self.get(&format!("/work_items/{id}"), &self.admin).await,
            200,
        )
    }

    async fn sweep(&self) -> usize {
        self.sweep_at(OffsetDateTime::now_utc()).await
    }

    async fn sweep_at(&self, now: OffsetDateTime) -> usize {
        sweep(&self.app.db.pool, Times::default(), now)
            .await
            .unwrap()
    }

    /// Moves what Matara has of the item's run and of its runner's last beat `secs` into the past.
    async fn age(&self, item: &str, secs: i64) {
        for q in [
            "UPDATE work_items SET actual_since = actual_since - make_interval(secs => $2) WHERE id = $1",
            "UPDATE runners_heard SET at = at - make_interval(secs => $2) WHERE work_item_id = $1",
        ] {
            sqlx::query(q)
                .bind(id(item))
                .bind(secs as f64)
                .execute(&self.app.db.pool)
                .await
                .unwrap();
        }
    }

    /// Moves what Matara has heard of the Floor's floor-services into the past.
    async fn age_link(&self, floor: &str, heard: i64, up: i64) {
        sqlx::query(
            "UPDATE floor_links SET heard_at = heard_at - make_interval(secs => $2), \
             up_since = up_since - make_interval(secs => $3) WHERE floor_id = $1",
        )
        .bind(id(floor))
        .bind(heard as f64)
        .bind(up as f64)
        .execute(&self.app.db.pool)
        .await
        .unwrap();
    }

    async fn link(&self, floor: &str) -> Value {
        self.ok(
            self.get(&format!("/floors/{floor}"), &self.admin).await,
            200,
        )["floor_services"]
            .clone()
    }

    async fn silences(&self, item: &str) -> i32 {
        sqlx::query_scalar("SELECT silences FROM work_items WHERE id = $1")
            .bind(id(item))
            .fetch_one(&self.app.db.pool)
            .await
            .unwrap()
    }

    async fn idempotency_rows(&self) -> i64 {
        sqlx::query_scalar("SELECT count(*) FROM idempotency_keys")
            .fetch_one(&self.app.db.pool)
            .await
            .unwrap()
    }

    async fn kinds(&self, wo: &str) -> Vec<(String, Value)> {
        sqlx::query_as(
            "SELECT kind, detail FROM history_events WHERE work_order_id = $1 ORDER BY seq",
        )
        .bind(id(wo))
        .fetch_all(&self.app.db.pool)
        .await
        .unwrap()
    }

    /// A Floor with a Work Order whose runner the account that runs the Floor reports running as run 1, and the
    /// account that serves it, heard just now (with no runner).
    async fn running(&self) -> (Floor, String, Infra, Infra) {
        let fl = self.floor().await;
        let runs = self.infra(&fl.id, "runs").await;
        let serves = self.infra(&fl.id, "serves").await;
        let wo = s(&self.submit(&fl, None).await["id"]).to_owned();
        self.ok(
            self.report(&wo, &runs.token, json!({"value": "running", "run": 1}))
                .await,
            200,
        );
        self.ok(self.beat(&fl.id, &serves.token, json!([])).await, 204);
        // heard without a gap for long, so the link gives no fresh allowance
        self.age_link(&fl.id, 0, 1000).await;
        (fl, wo, runs, serves)
    }
}

#[tokio::test]
async fn floor_services_beat_carries_the_runners_it_heard() {
    let c = Ctx::new().await;
    let (fl, wo, runs, serves) = c.running().await;
    assert_eq!(c.item(&wo).await["heard"], Value::Null);
    let keys = c.idempotency_rows().await;
    c.ok(
        c.beat(&fl.id, &serves.token, json!([{"work_item_id": wo}]))
            .await,
        204,
    );
    let heard = &c.item(&wo).await["heard"];
    assert!(heard["at"].is_string(), "{heard}");
    assert_eq!(heard["run"], Value::Null);
    c.ok(
        c.beat(
            &fl.id,
            &serves.token,
            json!([{"work_item_id": wo, "run": 1}]),
        )
        .await,
        204,
    );
    assert_eq!(c.item(&wo).await["heard"]["run"], 1);
    // R-IDEM: a heartbeat stores no idempotency row, and a repeat says it again
    assert_eq!(c.idempotency_rows().await, keys);
    // a beat is not news: no History
    assert!(
        c.kinds(&wo)
            .await
            .iter()
            .all(|(k, _)| k != "not_responding")
    );
    // a run older than actual.run is ignored; a beat without a run counts whatever the run
    c.ok(
        c.report(&wo, &runs.token, json!({"value": "running", "run": 2}))
            .await,
        200,
    );
    c.age(&wo, 30).await;
    let before = c.item(&wo).await["heard"].clone();
    c.ok(
        c.beat(
            &fl.id,
            &serves.token,
            json!([{"work_item_id": wo, "run": 1}]),
        )
        .await,
        204,
    );
    assert_eq!(c.item(&wo).await["heard"], before);
    c.ok(
        c.beat(&fl.id, &serves.token, json!([{"work_item_id": wo}]))
            .await,
        204,
    );
    assert_ne!(c.item(&wo).await["heard"]["at"], before["at"]);
    // a line Matara cannot use is skipped and the rest of the beat counts: one bad line must not stop the Floor's
    // runners being heard
    for bad in [
        json!("x"),
        json!({"work_item_id": "x"}),
        json!({"work_item_id": 7}),
        json!({"work_item_id": wo, "run": -1}),
        json!({"work_item_id": wo, "run": 2_147_483_648_i64}),
        json!({"work_item_id": wo, "run": 1.5}),
        json!({"work_item_id": wo, "run": "2"}),
    ] {
        c.age(&wo, 30).await;
        let before = c.item(&wo).await["heard"].clone();
        c.ok(
            c.beat(
                &fl.id,
                &serves.token,
                json!([bad.clone(), {"work_item_id": wo, "run": 2}]),
            )
            .await,
            204,
        );
        let after = c.item(&wo).await["heard"].clone();
        assert_ne!(after["at"], before["at"], "{bad}: the good line counts");
        assert_eq!(after["run"], 2, "{bad}");
    }
    // only a body that is not a heartbeat is refused
    for bad in [json!({"runners": "x"}), json!({"turn": 1}), json!("x")] {
        let auth = format!("Bearer {}", serves.token);
        let r = c
            .app
            .request(
                Method::PUT,
                &format!("/rest/v1/floors/{}/heartbeat", fl.id),
                &[
                    ("authorization", auth.as_str()),
                    ("content-type", "application/json"),
                ],
                Some(&bad.to_string()),
            )
            .await;
        assert!(
            [400, 422].contains(&r.status.as_u16()),
            "{bad}: {}",
            String::from_utf8_lossy(&r.body)
        );
    }
}

#[tokio::test]
async fn an_item_not_on_the_floor_or_finished_is_ignored_and_the_rest_of_the_beat_counts() {
    let c = Ctx::new().await;
    let (fl, wo, _runs, serves) = c.running().await;
    let other = c.floor().await;
    let theirs = s(&c.submit(&other, None).await["id"]).to_owned();
    let cancelled = s(&c.submit(&fl, None).await["id"]).to_owned();
    c.ok(
        c.post(
            &format!("/work_items/{cancelled}/cancel"),
            &c.member,
            json!({}),
        )
        .await,
        200,
    );
    let unknown = Uuid::now_v7().to_string();
    c.ok(
        c.beat(
            &fl.id,
            &serves.token,
            json!([{"work_item_id": theirs}, {"work_item_id": unknown}, {"work_item_id": cancelled}, {"work_item_id": wo}]),
        )
        .await,
        204,
    );
    assert!(c.item(&wo).await["heard"]["at"].is_string());
    assert_eq!(c.item(&theirs).await["heard"], Value::Null);
    assert_eq!(c.item(&cancelled).await["heard"], Value::Null);
}

#[tokio::test]
async fn only_the_account_that_serves_the_floor_sends_its_heartbeat() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let other = c.floor().await;
    let floor = c.ok(c.get(&format!("/floors/{}", fl.id), &c.admin).await, 200);
    assert_eq!(
        floor["floor_services"],
        json!({"heard_at": null, "up_since": null, "down_since": null})
    );
    let serves = c.infra(&fl.id, "serves").await;
    let runs = c.infra(&fl.id, "runs").await;
    c.ok(c.beat(&fl.id, &serves.token, json!([])).await, 204);
    let f = c.link(&fl.id).await;
    assert!(
        f["heard_at"].is_string() && f["up_since"].is_string(),
        "{f}"
    );
    assert_eq!(f["down_since"], Value::Null);
    // a Station's Worker (the credential a runner would beat with) cannot: only floor-services' own identity
    for t in [&runs.token, &c.admin, fl.w("manager")] {
        problem(&c.beat(&fl.id, t, json!([])).await, 403, "forbidden");
    }
    problem(
        &c.beat(&other.id, &serves.token, json!([])).await,
        403,
        "forbidden",
    );
    problem(
        &c.beat(&Uuid::now_v7().to_string(), &serves.token, json!([]))
            .await,
        404,
        "not_found",
    );
}

#[tokio::test]
async fn floor_services_heard_means_its_runners_can_be_heard() {
    // The beat that says floor-services is up is the beat that carries its runners: one credential, one path.
    // There is no way left for floor-services to be heard while it cannot pass its runners on (it needs no Worker
    // token for that), so a Floor whose runners all beat is never found silent.
    let c = Ctx::new().await;
    let (fl, wo, _runs, serves) = c.running().await;
    c.ok(
        c.beat(
            &fl.id,
            &serves.token,
            json!([{"work_item_id": wo, "run": 1}]),
        )
        .await,
        204,
    );
    c.age(&wo, 1000).await;
    c.ok(
        c.beat(
            &fl.id,
            &serves.token,
            json!([{"work_item_id": wo, "run": 1}]),
        )
        .await,
        204,
    );
    assert_eq!(c.sweep().await, 0);
    let r = c.get("/openapi.json", &c.admin).await.json();
    assert!(
        r["paths"]["/work_items/{id}/heartbeat"].is_null(),
        "no per-runner heartbeat"
    );
}

#[tokio::test]
async fn a_silent_runner_is_found_not_responding_and_a_new_run_is_asked_for() {
    let c = Ctx::new().await;
    let (fl, wo, runs, serves) = c.running().await;
    let beat = |run: i32| json!([{"work_item_id": wo, "run": run}]);
    // a new run has 2 minutes to be heard
    assert_eq!(c.sweep().await, 0);
    c.age(&wo, 110).await;
    assert_eq!(c.sweep().await, 0);
    c.age(&wo, 15).await;
    assert_eq!(c.sweep().await, 1);
    let item = c.item(&wo).await;
    assert_eq!(item["not_responding"]["run"], 1, "{item}");
    assert!(item["not_responding"]["since"].is_string());
    assert_eq!(item["not_responding"]["heard_at"], Value::Null);
    assert_eq!(item["wanted"]["run"], 2);
    assert_eq!(item["wanted"]["value"], "running");
    let ev: Vec<_> = c
        .kinds(&wo)
        .await
        .into_iter()
        .filter(|(k, _)| k == "not_responding")
        .collect();
    assert_eq!(ev.len(), 1);
    assert_eq!(ev[0].1["run"], 1);
    assert_eq!(ev[0].1["wanted_run"], 2);
    assert_eq!(ev[0].1["silences"], 1);
    // asked once: nothing more until the operator starts the new run
    c.age(&wo, 600).await;
    assert_eq!(c.sweep().await, 0);
    // the old runner coming back does not clear the finding; a runner of the new run does
    c.ok(c.beat(&fl.id, &serves.token, beat(1)).await, 204);
    c.sweep().await;
    assert_eq!(c.item(&wo).await["not_responding"]["run"], 1);
    c.ok(
        c.report(&wo, &runs.token, json!({"value": "running", "run": 2}))
            .await,
        200,
    );
    c.ok(c.beat(&fl.id, &serves.token, beat(2)).await, 204);
    assert_eq!(c.sweep().await, 0);
    assert_eq!(c.item(&wo).await["not_responding"], Value::Null);
    // heard within 60 s: responding
    c.age(&wo, 150).await;
    c.ok(c.beat(&fl.id, &serves.token, beat(2)).await, 204);
    assert_eq!(c.sweep().await, 0);
}

#[tokio::test]
async fn three_silences_in_a_row_hold_the_item_until_an_explicit_act() {
    let c = Ctx::new().await;
    let (_fl, wo, runs, _serves) = c.running().await;
    for n in 1..=3 {
        c.age(&wo, 200).await;
        assert_eq!(c.sweep().await, 1, "silence {n}");
        let item = c.item(&wo).await;
        assert_eq!(item["wanted"]["run"], n + 1);
        if n < 3 {
            assert_eq!(item["wanted"]["value"], "running", "{item}");
            c.ok(
                c.report(&wo, &runs.token, json!({"value": "running", "run": n + 1}))
                    .await,
                200,
            );
        } else {
            assert_eq!(item["wanted"]["value"], "idle", "{item}");
            assert_eq!(item["wanted"]["reason"], "held_not_responding");
            assert_eq!(
                item["wanted"]["detail"],
                "the runner did not respond 3 times in a row, each time for 60 s or more"
            );
        }
    }
    let kinds: Vec<String> = c.kinds(&wo).await.into_iter().map(|(k, _)| k).collect();
    assert_eq!(
        &kinds[kinds.len() - 2..],
        ["not_responding", "wanted_changed"]
    );
    // held: nothing is judged however long it lasts
    c.age(&wo, 1000).await;
    assert_eq!(c.sweep().await, 0);
    // the customer retries: the count starts again from 0
    c.ok(
        c.post(&format!("/work_items/{wo}/retry"), &c.member, json!({}))
            .await,
        200,
    );
    assert_eq!(c.item(&wo).await["wanted"]["value"], "running");
    assert_eq!(c.silences(&wo).await, 0);
    c.ok(
        c.report(&wo, &runs.token, json!({"value": "running", "run": 4}))
            .await,
        200,
    );
    c.age(&wo, 200).await;
    assert_eq!(c.sweep().await, 1);
    assert_eq!(c.item(&wo).await["wanted"]["value"], "running");
}

#[tokio::test]
async fn the_hold_names_the_configured_silence() {
    let c = Ctx::new().await;
    let (_fl, wo, runs, _serves) = c.running().await;
    let t = Times {
        silent_after: Duration::seconds(7),
    };
    for n in 1..=3 {
        c.age(&wo, 200).await;
        assert_eq!(
            sweep(&c.app.db.pool, t, OffsetDateTime::now_utc())
                .await
                .unwrap(),
            1
        );
        if n < 3 {
            c.ok(
                c.report(&wo, &runs.token, json!({"value": "running", "run": n + 1}))
                    .await,
                200,
            );
        }
    }
    assert_eq!(
        c.item(&wo).await["wanted"]["detail"],
        "the runner did not respond 3 times in a row, each time for 7 s or more"
    );
}

#[tokio::test]
async fn a_run_heard_for_ten_minutes_forgets_its_silences() {
    let c = Ctx::new().await;
    let (fl, wo, runs, serves) = c.running().await;
    c.age(&wo, 200).await;
    assert_eq!(c.sweep().await, 1);
    c.ok(
        c.report(&wo, &runs.token, json!({"value": "running", "run": 2}))
            .await,
        200,
    );
    let beat = json!([{"work_item_id": wo, "run": 2}]);
    c.ok(c.beat(&fl.id, &serves.token, beat.clone()).await, 204);
    assert_eq!(c.sweep().await, 0);
    assert_eq!(c.silences(&wo).await, 1);
    c.age(&wo, 601).await;
    c.ok(c.beat(&fl.id, &serves.token, beat).await, 204);
    assert_eq!(c.sweep().await, 0);
    assert_eq!(c.silences(&wo).await, 0);
}

#[tokio::test]
async fn no_runner_is_judged_while_floor_services_is_silent_and_its_return_gives_a_fresh_allowance()
{
    let c = Ctx::new().await;
    let (fl, wo, _runs, serves) = c.running().await;
    // floor-services not heard for 21 s, the runner silent for long: the link is down, nobody is judged
    c.age_link(&fl.id, 21, 21).await;
    c.age(&wo, 1000).await;
    assert_eq!(c.sweep().await, 0);
    let f = c.link(&fl.id).await;
    assert!(f["down_since"].is_string(), "{f}");
    assert_eq!(c.item(&wo).await["not_responding"], Value::Null);
    // heard again: up since now, and the runners have 60 s from then
    c.ok(c.beat(&fl.id, &serves.token, json!([])).await, 204);
    let f = c.link(&fl.id).await;
    assert_eq!(f["down_since"], Value::Null);
    assert_eq!(f["up_since"], f["heard_at"]);
    assert_eq!(c.sweep().await, 0);
    c.age_link(&fl.id, 0, 61).await;
    assert_eq!(c.sweep().await, 1);
    // a gap shorter than 20 s is no gap: up_since stays
    c.age_link(&fl.id, 10, 0).await;
    c.ok(c.beat(&fl.id, &serves.token, json!([])).await, 204);
    let f = c.link(&fl.id).await;
    assert_ne!(f["up_since"], f["heard_at"]);
}

#[tokio::test]
async fn a_beat_between_the_unlocked_read_and_the_locked_judgement_counts() {
    let c = Ctx::new().await;
    let (fl, wo, _runs, serves) = c.running().await;
    c.age(&wo, 1000).await;
    let now = OffsetDateTime::now_utc();
    let t = Times::default();
    // the sweep's unlocked read finds the runner silent
    let mut conn = c.app.db.pool.acquire().await.unwrap();
    let found: Vec<_> = heard::candidates(&mut conn)
        .await
        .unwrap()
        .into_iter()
        .filter(|x| x.id == id(&wo) && rule::judge(t, &x.facts(), now) == Verdict::NotResponding)
        .collect();
    drop(conn);
    assert_eq!(found.len(), 1);
    // the runner's beat lands before the sweep takes the Work Order lock
    c.ok(
        c.beat(
            &fl.id,
            &serves.token,
            json!([{"work_item_id": wo, "run": 1}]),
        )
        .await,
        204,
    );
    assert!(
        !judge_one(&c.app.db.pool, t, id(&wo), found[0].work_order_id, now)
            .await
            .unwrap()
    );
    assert_eq!(c.item(&wo).await["not_responding"], Value::Null);
    assert_eq!(c.item(&wo).await["wanted"]["run"], 0);
}

#[tokio::test]
async fn the_wall_clock_jumping_an_hour_finds_nobody_silent() {
    let t = Times::default();
    // beat just before the sweep, at the new time
    let c = Ctx::new().await;
    let (fl, wo, _runs, _serves) = c.running().await;
    let mut conn = c.app.db.pool.acquire().await.unwrap();
    heard::beat(
        &mut conn,
        t,
        id(&fl.id),
        OffsetDateTime::now_utc(),
        &[id(&wo)],
        &[Some(1)],
    )
    .await
    .unwrap();
    let jump = OffsetDateTime::now_utc() + Duration::hours(1);
    heard::beat(&mut conn, t, id(&fl.id), jump, &[id(&wo)], &[Some(1)])
        .await
        .unwrap();
    drop(conn);
    assert_eq!(c.sweep_at(jump + Duration::seconds(1)).await, 0);
    assert_eq!(c.item(&wo).await["not_responding"], Value::Null);
    // the sweep first, then the beat: the link is found down, then up again with a fresh allowance
    let (fl, wo, _runs, _serves) = c.running().await;
    let mut conn = c.app.db.pool.acquire().await.unwrap();
    heard::beat(
        &mut conn,
        t,
        id(&fl.id),
        OffsetDateTime::now_utc(),
        &[id(&wo)],
        &[Some(1)],
    )
    .await
    .unwrap();
    drop(conn);
    let jump = OffsetDateTime::now_utc() + Duration::hours(1);
    assert_eq!(c.sweep_at(jump).await, 0);
    assert!(c.link(&fl.id).await["down_since"].is_string());
    let mut conn = c.app.db.pool.acquire().await.unwrap();
    heard::beat(
        &mut conn,
        t,
        id(&fl.id),
        jump + Duration::seconds(1),
        &[id(&wo)],
        &[Some(1)],
    )
    .await
    .unwrap();
    drop(conn);
    assert_eq!(c.sweep_at(jump + Duration::seconds(2)).await, 0);
    assert_eq!(c.item(&wo).await["not_responding"], Value::Null);
}

#[tokio::test]
async fn the_first_sweep_waits_the_links_silence_after_matara_starts() {
    let c = Ctx::new().await;
    let (_fl, wo, _runs, _serves) = c.running().await;
    // silent for long, link heard just now: the first sweep that runs finds it
    c.age(&wo, 1000).await;
    // 3 s silence: the link's is 1 s, sweeps every 250 ms
    let t = Times {
        silent_after: Duration::seconds(3),
    };
    let (stop, rx) = tokio::sync::watch::channel(false);
    let job = spawn_responding_sweep(c.app.db.pool.clone(), t, rx);
    tokio::time::sleep(std::time::Duration::from_millis(500)).await;
    assert_eq!(
        c.item(&wo).await["not_responding"],
        Value::Null,
        "no sweep before 1 s"
    );
    // keep the link heard while the first sweep comes
    let mut found = false;
    for _ in 0..20 {
        let mut conn = c.app.db.pool.acquire().await.unwrap();
        heard::beat(
            &mut conn,
            t,
            id(&_fl.id),
            OffsetDateTime::now_utc(),
            &[],
            &[],
        )
        .await
        .unwrap();
        drop(conn);
        tokio::time::sleep(std::time::Duration::from_millis(100)).await;
        if c.item(&wo).await["not_responding"].is_object() {
            found = true;
            break;
        }
    }
    stop.send(true).unwrap();
    job.await.unwrap();
    assert!(found, "the first sweep ran after the link's silence");
}
