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

impl Ctx {
    async fn new() -> Ctx {
        let app = TestApp::new().await;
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
            counter: AtomicU32::new(0),
            owner,
            admin,
            member,
            viewer,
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

    async fn put_cursor(&self, item: &str, t: &str, from: i64, to: i64) -> Reply {
        self.call(
            Method::PUT,
            &format!("/work_items/{item}/cursor"),
            t,
            Some(json!({"from": from, "to": to})),
        )
        .await
    }

    async fn repository(&self, item: &str, t: &str, b: Value) -> Reply {
        self.post(&format!("/work_items/{item}/repositories"), t, b)
            .await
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
                let r = self
                    .made("/stations", a, json!({"name": s, "group_id": groups[g]}))
                    .await;
                st.insert(*s, r["id"].as_str().unwrap().to_owned());
            }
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
        self.made(
            "/work_orders",
            &self.member,
            json!({"floor_id": fl.id, "title": "T", "request": "R", "budget_nano": "1000000"}),
        )
        .await
    }

    async fn child(&self, fl: &Floor, by: &str, parent: &str, to: &str) -> Value {
        let b = json!({"parent_id": parent, "supplying_station_id": fl.s(to), "title": "C", "request": "r", "budget_nano": "1000"});
        let r = self.post("/work_items", fl.w(by), b).await;
        self.ok(r, 201)
    }

    async fn events(&self, wo: &str) -> Vec<(i64, String, String, Option<Uuid>, Value)> {
        sqlx::query_as(
            "SELECT seq, kind, work_item_id::text, actor_station_id, detail FROM history_events \
             WHERE work_order_id = $1 ORDER BY seq",
        )
        .bind(wo.parse::<Uuid>().unwrap())
        .fetch_all(&self.app.db.pool)
        .await
        .unwrap()
    }

    async fn last_seq(&self, wo: &str) -> i64 {
        self.events(wo).await.last().unwrap().0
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

#[tokio::test]
async fn a_cursor_moves_forward_by_compare_and_set_and_each_move_is_in_history() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let wo = c.submit(&fl).await;
    let id = s(&wo["id"]);
    let mgr = fl.w("manager");
    assert_eq!(wo["cursor"], 0);

    let first = c.last_seq(id).await;
    let moved = c.ok(c.put_cursor(id, mgr, 0, first).await, 200);
    assert_eq!(moved["cursor"], first);
    let ev = c.events(id).await;
    let (_, kind, item, actor, detail) = ev.last().unwrap();
    assert_eq!(kind, "cursor_moved");
    assert_eq!(item, id);
    assert_eq!(
        actor.map(|a| a.to_string()).as_deref(),
        Some(fl.s("manager"))
    );
    assert_eq!(detail, &json!({"from": 0, "to": first}));
    let n = ev.len();

    let again = c.ok(c.put_cursor(id, mgr, 0, first).await, 200);
    assert_eq!(again["cursor"], first, "already at to: a success");
    assert_eq!(c.events(id).await.len(), n, "and no new event");

    problem(&c.put_cursor(id, mgr, 0, first + 1).await, 409, "conflict");
    field(
        &c.put_cursor(id, mgr, first, first - 1).await,
        "/to",
        "out_of_range",
    );
    field(&c.put_cursor(id, mgr, -1, 0).await, "/from", "out_of_range");
    let last = c.last_seq(id).await;
    field(
        &c.put_cursor(id, mgr, first, last + 1).await,
        "/to",
        "out_of_range",
    );

    let read = c.ok(c.get(&format!("/work_orders/{id}"), &c.viewer).await, 200);
    assert_eq!(read["cursor"], first);

    let to = c.last_seq(id).await;
    let second = c.ok(c.put_cursor(id, mgr, first, to).await, 200);
    assert_eq!(second["cursor"], to);
    let ev = c.events(id).await;
    assert_eq!(ev.last().unwrap().4, json!({"from": first, "to": to}));
}

#[tokio::test]
async fn only_a_worker_of_the_supplying_station_with_work_moves_a_cursor() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let wo = c.submit(&fl).await;
    let id = s(&wo["id"]);
    let kid = c.child(&fl, "manager", id, "impl-manager").await;
    let kid = s(&kid["id"]);
    let last = c.last_seq(id).await;

    problem(
        &c.put_cursor(id, &c.member, 0, last).await,
        403,
        "forbidden",
    );
    problem(&c.put_cursor(id, &c.admin, 0, last).await, 403, "forbidden");
    problem(
        &c.put_cursor(kid, fl.w("manager"), 0, last).await,
        403,
        "forbidden",
    );
    let reader = c.worker(fl.s("impl-manager"), &[Scope::Read]).await;
    problem(&c.put_cursor(kid, &reader, 0, last).await, 403, "forbidden");
    problem(
        &c.put_cursor(id, fl.w("build"), 0, last).await,
        404,
        "not_found",
    );
    let moved = c.ok(c.put_cursor(kid, fl.w("impl-manager"), 0, last).await, 200);
    assert_eq!(moved["cursor"], last);
    let r = c
        .call(
            Method::PUT,
            &format!("/work_items/{kid}/cursor"),
            fl.w("impl-manager"),
            Some(json!({"from": 0, "to": 1, "extra": true})),
        )
        .await;
    assert_eq!(r.status, 422, "{}", String::from_utf8_lossy(&r.body));
}

#[tokio::test]
async fn a_station_worker_sees_only_its_readable_history_as_the_limit() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let wo = c.submit(&fl).await;
    let id = s(&wo["id"]);
    let kid = c.child(&fl, "manager", id, "impl-manager").await;
    let kid = s(&kid["id"]);
    let r = c
        .repository(id, fl.w("manager"), json!({"name": "only-mine"}))
        .await;
    c.ok(r, 201);
    let visible: Vec<i64> = c
        .events(id)
        .await
        .into_iter()
        .filter(|e| e.2 == kid)
        .map(|e| e.0)
        .collect();
    let all = c.last_seq(id).await;
    let mine = *visible.last().unwrap();
    assert!(mine < all);
    field(
        &c.put_cursor(kid, fl.w("impl-manager"), 0, all).await,
        "/to",
        "out_of_range",
    );
    c.ok(c.put_cursor(kid, fl.w("impl-manager"), 0, mine).await, 200);
}

#[tokio::test]
async fn a_repository_is_created_by_the_items_supplier_and_listed_for_whoever_reads_the_work_order()
{
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let wo = c.submit(&fl).await;
    let id = s(&wo["id"]);
    let kid = c.child(&fl, "manager", id, "impl-manager").await;
    let kid = s(&kid["id"]);

    let r = c
        .repository(
            kid,
            fl.w("impl-manager"),
            json!({"name": "app", "deliverable": true}),
        )
        .await;
    let app = c.ok(r, 201);
    assert_eq!(app["kind"], "repository");
    assert_eq!(app["work_order_id"], id);
    assert_eq!(app["name"], "app");
    assert_eq!(app["deliverable"], true);
    let ev = c.events(id).await;
    let (_, kind, item, actor, detail) = ev.last().unwrap();
    assert_eq!(kind, "repository_created");
    assert_eq!(item, kid, "on the Work Item that created it");
    assert_eq!(
        actor.map(|a| a.to_string()).as_deref(),
        Some(fl.s("impl-manager"))
    );
    assert_eq!(
        detail,
        &json!({"repository_id": app["id"], "name": "app", "deliverable": true})
    );

    let r = c
        .repository(id, fl.w("manager"), json!({"name": "notes"}))
        .await;
    let notes = c.ok(r, 201);
    assert_eq!(notes["deliverable"], false);

    let r = c
        .repository(id, fl.w("manager"), json!({"name": "app"}))
        .await;
    let j = problem(&r, 409, "conflict");
    assert_eq!(j["errors"][0]["pointer"], "/name");
    for bad in ["", "-x", "a.git", "a/b"] {
        let r = c
            .repository(id, fl.w("manager"), json!({"name": bad}))
            .await;
        field(&r, "/name", "invalid_format");
    }
    let r = c
        .repository(kid, fl.w("manager"), json!({"name": "x"}))
        .await;
    problem(&r, 403, "forbidden");
    let r = c.repository(id, &c.member, json!({"name": "x"})).await;
    problem(&r, 403, "forbidden");
    let r = c.repository(id, fl.w("build"), json!({"name": "x"})).await;
    problem(&r, 404, "not_found");
    let reader = c.worker(fl.s("manager"), &[Scope::Read]).await;
    let r = c.repository(id, &reader, json!({"name": "x"})).await;
    problem(&r, 403, "forbidden");

    let path = format!("/work_orders/{id}/repositories");
    for t in [
        c.viewer.as_str(),
        c.member.as_str(),
        fl.w("manager"),
        fl.w("impl-manager"),
    ] {
        let page = c.ok(c.get(&path, t).await, 200);
        let names: Vec<&str> = page["data"]
            .as_array()
            .unwrap()
            .iter()
            .map(|r| s(&r["name"]))
            .collect();
        assert_eq!(names, ["app", "notes"]);
    }
    problem(&c.get(&path, fl.w("build")).await, 404, "not_found");
    problem(
        &c.get(&format!("/work_orders/{kid}/repositories"), &c.viewer)
            .await,
        404,
        "not_found",
    );

    let only = c.ok(
        c.get(&format!("{path}?deliverable=true"), &c.viewer).await,
        200,
    );
    assert_eq!(only["data"].as_array().unwrap().len(), 1);
    assert_eq!(only["data"][0]["name"], "app");

    let one = c.ok(c.get(&format!("{path}?limit=1"), &c.viewer).await, 200);
    assert_eq!(one["data"][0]["name"], "app");
    let next = s(&one["next_cursor"]).to_owned();
    let two = c.ok(
        c.get(&format!("{path}?limit=1&after={next}"), &c.viewer)
            .await,
        200,
    );
    assert_eq!(two["data"][0]["name"], "notes");
    assert!(two["next_cursor"].is_null());
}

#[tokio::test]
async fn a_repository_create_replays_for_the_same_idempotency_key() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let wo = c.submit(&fl).await;
    let id = s(&wo["id"]);
    let path = format!("/work_items/{id}/repositories");
    let body = json!({"name": "app", "deliverable": true});
    let a = c
        .call_key(
            Method::POST,
            &path,
            fl.w("manager"),
            Some(body.clone()),
            "same",
        )
        .await;
    let b = c
        .call_key(Method::POST, &path, fl.w("manager"), Some(body), "same")
        .await;
    let (a, b) = (c.ok(a, 201), c.ok(b, 201));
    assert_eq!(a["id"], b["id"]);
    let created = c
        .events(id)
        .await
        .into_iter()
        .filter(|e| e.1 == "repository_created")
        .count();
    assert_eq!(created, 1);
}
