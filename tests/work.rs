//! S6 (Work): SPEC §4 and §5.5, domain §3–§5 over the real router and a real database, with tokens minted through
//! the fixtures. Covers every transition, its refusals, idempotent replays and the three concurrency properties.

mod support;

use axum::http::Method;
use matara::{domain::principal::Scope, store::tokens::Holder};
use serde_json::{Value, json};
use std::{
    collections::HashMap,
    sync::{
        Arc,
        atomic::{AtomicU32, Ordering},
    },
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
    admin: String,
    member: String,
    owner: Uuid,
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

impl Ctx {
    async fn new() -> Arc<Ctx> {
        let app = TestApp::new().await;
        let owner = insert_user_with(&app.db, "owner", "active").await;
        let admin = insert_user_with(&app.db, "admin", "active").await;
        let member = insert_user_with(&app.db, "member", "active").await;
        let mint = |id| mint_token(&app.db, &app.state.keys, Holder::User(id), &ALL, None);
        let (admin, member) = (mint(admin).await.secret, mint(member).await.secret);
        Arc::new(Ctx {
            app,
            counter: AtomicU32::new(0),
            admin,
            member,
            owner,
        })
    }

    async fn user(&self, role: &str, scopes: &[Scope]) -> String {
        let id = insert_user_with(&self.app.db, role, "active").await;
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

    async fn call(&self, method: Method, path: &str, t: &str, body: Option<Value>) -> Reply {
        let n = self.counter.fetch_add(1, Ordering::SeqCst);
        self.call_key(method, path, t, body, &format!("k-{n}"))
            .await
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

    async fn get(&self, p: &str, t: &str) -> Reply {
        self.call(Method::GET, p, t, None).await
    }
    async fn post(&self, p: &str, t: &str, b: Value) -> Reply {
        self.call(Method::POST, p, t, Some(b)).await
    }
    async fn patch(&self, p: &str, t: &str, b: Value) -> Reply {
        self.call(Method::PATCH, p, t, Some(b)).await
    }

    async fn ok(&self, r: Reply, status: u16) -> Value {
        assert_eq!(r.status, status, "{}", String::from_utf8_lossy(&r.body));
        r.json()
    }

    async fn made(&self, p: &str, t: &str, b: Value) -> Value {
        let r = self.post(p, t, b).await;
        self.ok(r, 201).await
    }

    /// manager (root of top) -> impl-manager (root of impl: build, review), plan-manager (root of plan).
    async fn floor(&self) -> Floor {
        let a = &self.admin;
        let name = format!("f-{}", Uuid::now_v7());
        let f = self
            .made("/floors", a, json!({"name": name, "top_group_name": "top"}))
            .await;
        let rev = f["default_revision_id"].as_str().unwrap().to_owned();
        let tree = self
            .ok(self.get(&format!("/floor_revisions/{rev}"), a).await, 200)
            .await;
        let mut groups: HashMap<&str, String> = HashMap::new();
        groups.insert("top", tree["top_group_id"].as_str().unwrap().to_owned());
        let mut st = HashMap::new();
        let layout: [(&str, Option<&str>, &[&'static str]); 3] = [
            ("top", None, &["manager"]),
            ("impl", Some("top"), &["impl-manager", "build", "review"]),
            ("plan", Some("top"), &["plan-manager"]),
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
                let b = json!({"name": s, "group_id": groups[g]});
                let r = self.made("/stations", a, b).await;
                st.insert(*s, r["id"].as_str().unwrap().to_owned());
            }
        }
        let mut workers = HashMap::new();
        for (n, id) in &st {
            let sid = insert_service_account(
                &self.app.db,
                Some(id.parse().unwrap()),
                None,
                "active",
                self.owner,
            )
            .await;
            let t = mint_token(
                &self.app.db,
                &self.app.state.keys,
                Holder::ServiceAccount(sid),
                &RW,
                None,
            )
            .await
            .secret;
            workers.insert(*n, t);
        }
        Floor {
            id: f["id"].as_str().unwrap().into(),
            rev,
            st,
            workers,
        }
    }

    async fn submit(&self, fl: &Floor, budget: &str) -> Value {
        let wo = self.submit_only(fl, budget).await;
        self.commit(fl, "manager", wo["id"].as_str().unwrap()).await
    }

    async fn submit_only(&self, fl: &Floor, budget: &str) -> Value {
        self.made(
            "/work_orders",
            &self.member,
            json!({"floor_id": fl.id, "title": "T", "request": "R", "budget_nano": budget}),
        )
        .await
    }

    async fn child(&self, fl: &Floor, by: &str, parent: &str, to: &str, budget: &str) -> Value {
        let ch = self.child_only(fl, by, parent, to, budget).await;
        self.commit(fl, to, ch["id"].as_str().unwrap()).await
    }

    async fn child_only(
        &self,
        fl: &Floor,
        by: &str,
        parent: &str,
        to: &str,
        budget: &str,
    ) -> Value {
        self.made(
            "/work_items",
            fl.w(by),
            json!({"parent_id": parent, "supplying_station_id": fl.s(to), "title": "C", "request": "r", "budget_nano": budget}),
        )
        .await
    }

    async fn commit(&self, fl: &Floor, supplier: &str, id: &str) -> Value {
        self.ok(
            self.post(
                &format!("/work_items/{id}/commit"),
                fl.w(supplier),
                json!({"understanding": "understood"}),
            )
            .await,
            200,
        )
        .await
    }

    async fn item(&self, id: &str) -> Value {
        self.ok(
            self.get(&format!("/work_items/{id}"), &self.admin).await,
            200,
        )
        .await
    }

    async fn state(&self, id: &str) -> String {
        self.item(id).await["state"].as_str().unwrap().to_owned()
    }

    async fn all(&self, path: &str, t: &str, limit: u32) -> Vec<Value> {
        let sep = if path.contains('?') { '&' } else { '?' };
        let mut out = Vec::new();
        let mut after: Option<String> = None;
        loop {
            let mut p = format!("{path}{sep}limit={limit}");
            if let Some(a) = &after {
                p.push_str(&format!("&after={a}"));
            }
            let j = self.ok(self.get(&p, t).await, 200).await;
            out.extend(j["data"].as_array().unwrap().iter().cloned());
            match j["next_cursor"].as_str() {
                Some(c) => after = Some(c.to_owned()),
                None => return out,
            }
        }
    }

    async fn events(&self, wo: &str) -> Vec<(String, String)> {
        let rows: Vec<(String, Uuid)> = sqlx::query_as(
            "SELECT kind, work_item_id FROM history_events WHERE work_order_id = $1 ORDER BY seq",
        )
        .bind(wo.parse::<Uuid>().unwrap())
        .fetch_all(&self.app.db.pool)
        .await
        .unwrap();
        rows.into_iter().map(|(k, i)| (k, i.to_string())).collect()
    }

    /// The kinds of a Work Order's History, without `wanted_changed` (the run record, `tests/run_record.rs`).
    async fn kinds(&self, wo: &str) -> Vec<String> {
        self.events(wo)
            .await
            .into_iter()
            .map(|e| e.0)
            .filter(|k| k != "wanted_changed")
            .collect()
    }

    async fn detail(&self, wo: &str, kind: &str) -> Vec<Value> {
        let rows: Vec<Value> = sqlx::query_scalar(
            "SELECT detail FROM history_events WHERE work_order_id = $1 AND kind = $2 ORDER BY seq",
        )
        .bind(wo.parse::<Uuid>().unwrap())
        .bind(kind)
        .fetch_all(&self.app.db.pool)
        .await
        .unwrap();
        rows
    }
}

fn problem(r: &Reply, status: u16, code: &str) {
    assert_eq!(r.status, status, "{}", String::from_utf8_lossy(&r.body));
    assert_eq!(
        r.json()["code"],
        code,
        "{}",
        String::from_utf8_lossy(&r.body)
    );
}

// ---------------------------------------------------------------- T1

#[tokio::test]
async fn t1_submit_freezes_the_revision_and_writes_submitted() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let wo = c.submit_only(&fl, "1000").await;
    assert_eq!(wo["kind"], "work_order");
    assert_eq!(wo["state"], "in_handoff");
    assert_eq!(wo["attempt"], 1);
    assert_eq!(wo["budget_nano"], "1000");
    assert_eq!(
        (wo["spent_nano"].as_str(), wo["own_spend_nano"].as_str()),
        (Some("0"), Some("0"))
    );
    assert_eq!(wo["supplying_station_id"], fl.s("manager"));
    assert_eq!(wo["current_station_id"], fl.s("manager"));
    assert_eq!(wo["floor_revision_id"], fl.rev);
    assert_eq!(wo["work_order_id"], wo["id"]);
    assert_eq!(wo["submitted_by"]["kind"], "user");
    assert_eq!(wo["submitted_by"]["id"], wo["submitted_by_id"]);
    let rev = c
        .ok(
            c.get(&format!("/floor_revisions/{}", fl.rev), &c.admin)
                .await,
            200,
        )
        .await;
    assert!(rev["frozen_at"].is_string(), "T1 freezes the Revision");
    assert_eq!(c.kinds(wo["id"].as_str().unwrap()).await, ["submitted"]);
    let d = &c.detail(wo["id"].as_str().unwrap(), "submitted").await[0];
    assert_eq!(d["budget_nano"], "1000");
    assert_eq!(d["queued_reason"], Value::Null);
    // the Revision is now frozen: building on it is refused
    let r = c
        .post(
            "/stations",
            &c.admin,
            json!({"name": "late", "group_id": rev["top_group_id"]}),
        )
        .await;
    problem(&r, 409, "revision_frozen");
}

#[tokio::test]
async fn t1_refusals_and_service_account_submitter() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let body = json!({"floor_id": fl.id, "title": "T", "request": "R", "budget_nano": "5"});
    // Station Workers and viewers may not submit; a missing scope neither
    problem(
        &c.post("/work_orders", fl.w("manager"), body.clone()).await,
        403,
        "forbidden",
    );
    let viewer = c.user("viewer", &ALL).await;
    problem(
        &c.post("/work_orders", &viewer, body.clone()).await,
        403,
        "forbidden",
    );
    let no_work = c.user("member", &[Scope::Read]).await;
    problem(
        &c.post("/work_orders", &no_work, body.clone()).await,
        403,
        "forbidden",
    );
    // ADR-0015: a member Service Account without a Station may submit
    let sa = insert_service_account(&c.app.db, None, Some("member"), "active", c.owner).await;
    let t = mint_token(
        &c.app.db,
        &c.app.state.keys,
        Holder::ServiceAccount(sa),
        &RW,
        None,
    )
    .await
    .secret;
    let customer = insert_user_with(&c.app.db, "member", "active").await;
    let mut sa_body = body.clone();
    sa_body["customer_id"] = json!(customer.to_string());
    let wo = c.ok(c.post("/work_orders", &t, sa_body).await, 201).await;
    assert_eq!(
        wo["submitted_by"],
        json!({"kind": "service_account", "id": sa.to_string()})
    );
    // validation
    for bad in [
        json!("0"),
        json!("-1"),
        json!("1.5"),
        json!(null),
        json!("9223372036854775808"),
    ] {
        let mut b = body.clone();
        b["budget_nano"] = bad;
        assert_eq!(c.post("/work_orders", &c.member, b).await.status, 422);
    }
    let mut b = body.clone();
    b["title"] = json!("t".repeat(1001));
    assert_eq!(
        c.post("/work_orders", &c.member, b).await.json()["errors"][0]["pointer"],
        "/title"
    );
    let mut b = body.clone();
    b["outcome_id"] = json!(Uuid::now_v7().to_string());
    assert_eq!(
        c.post("/work_orders", &c.member, b).await.json()["errors"][0]["code"],
        "invalid_reference"
    );
    let mut b = body.clone();
    b["unknown"] = json!(1);
    assert_eq!(c.post("/work_orders", &c.member, b).await.status, 422);
    // a Revision with a group lacking a Root Station cannot be submitted to
    let rev = c
        .ok(
            c.get(&format!("/floor_revisions/{}", fl.rev), &c.admin)
                .await,
            200,
        )
        .await;
    let fork = c
        .made(
            "/floor_revisions",
            &c.admin,
            json!({"from_revision_id": rev["id"]}),
        )
        .await;
    let g = c
        .made(
            "/station_groups",
            &c.admin,
            json!({"name": "empty", "parent_group_id": fork["top_group_id"]}),
        )
        .await;
    assert!(g["root_station_id"].is_null());
    let mut b = body.clone();
    b["floor_revision_id"] = fork["id"].clone();
    problem(
        &c.post("/work_orders", &c.member, b).await,
        409,
        "invalid_state",
    );
}

#[tokio::test]
async fn a_service_account_submitting_names_a_customer_user() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let sa = insert_service_account(&c.app.db, None, Some("member"), "active", c.owner).await;
    let t = mint_token(
        &c.app.db,
        &c.app.state.keys,
        Holder::ServiceAccount(sa),
        &RW,
        None,
    )
    .await
    .secret;
    let customer = insert_user_with(&c.app.db, "member", "active").await;
    let body = json!({"floor_id": fl.id, "title": "T", "request": "R", "budget_nano": "5"});
    let refused = |r: Reply, code: &str| {
        problem(&r, 422, "invalid_field");
        let e = &r.json()["errors"][0];
        assert_eq!(
            (e["pointer"].as_str(), e["code"].as_str()),
            (Some("/customer_id"), Some(code))
        );
    };
    // no customer, or a null one
    refused(c.post("/work_orders", &t, body.clone()).await, "required");
    let mut b = body.clone();
    b["customer_id"] = json!(null);
    refused(c.post("/work_orders", &t, b).await, "required");
    // a customer that is no User: unknown, or the Service Account itself
    for id in [Uuid::now_v7(), sa] {
        let mut b = body.clone();
        b["customer_id"] = json!(id.to_string());
        refused(c.post("/work_orders", &t, b).await, "invalid_reference");
    }
    let n: i64 = sqlx::query_scalar("SELECT count(*) FROM work_items")
        .fetch_one(&c.app.db.pool)
        .await
        .unwrap();
    assert_eq!(n, 0, "nothing was written by a refused submit");
    // naming a User works
    let mut b = body.clone();
    b["customer_id"] = json!(customer.to_string());
    let wo = c.ok(c.post("/work_orders", &t, b).await, 201).await;
    assert_eq!(wo["customer_id"], json!(customer.to_string()));
    // a User submitting is as before: no customer needed
    let wo = c.made("/work_orders", &c.member, body.clone()).await;
    assert_eq!(wo["customer_id"], Value::Null);
}

#[tokio::test]
async fn a_service_account_work_orders_customer_can_change_but_not_be_cleared() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let sa = insert_service_account(&c.app.db, None, Some("member"), "active", c.owner).await;
    let t = mint_token(
        &c.app.db,
        &c.app.state.keys,
        Holder::ServiceAccount(sa),
        &RW,
        None,
    )
    .await
    .secret;
    let first = insert_user_with(&c.app.db, "member", "active").await;
    let second = insert_user_with(&c.app.db, "member", "active").await;
    let wo = c
        .made(
            "/work_orders",
            &t,
            json!({"floor_id": fl.id, "title": "T", "request": "R", "budget_nano": "5",
                   "customer_id": first.to_string()}),
        )
        .await;
    let p = format!("/work_orders/{}", wo["id"].as_str().unwrap());
    // cleared: refused, by the submitter and by anyone else, and nothing changes
    for who in [t.as_str(), c.member.as_str(), c.admin.as_str()] {
        let r = c.patch(&p, who, json!({"customer_id": null})).await;
        problem(&r, 422, "invalid_field");
        let e = &r.json()["errors"][0];
        assert_eq!(
            (e["pointer"].as_str(), e["code"].as_str()),
            (Some("/customer_id"), Some("required"))
        );
    }
    let r = c
        .patch(
            &p,
            &c.member,
            json!({"customer_id": null, "due_on": "2031-02-03"}),
        )
        .await;
    problem(&r, 422, "invalid_field");
    let now = c.ok(c.get(&p, &c.member).await, 200).await;
    assert_eq!(
        (now["customer_id"].clone(), now["due_on"].clone()),
        (json!(first.to_string()), Value::Null)
    );
    // changed to another User, or to no change: fine; a no User is still invalid_reference
    let r = c
        .ok(
            c.patch(&p, &c.member, json!({"customer_id": second.to_string()}))
                .await,
            200,
        )
        .await;
    assert_eq!(r["customer_id"], json!(second.to_string()));
    problem(
        &c.patch(
            &p,
            &c.member,
            json!({"customer_id": Uuid::now_v7().to_string()}),
        )
        .await,
        422,
        "invalid_field",
    );
    // a Work Order a User submitted may still lose its customer
    let own = c
        .made(
            "/work_orders",
            &c.member,
            json!({"floor_id": fl.id, "title": "T", "request": "R", "budget_nano": "5",
                   "customer_id": first.to_string()}),
        )
        .await;
    let r = c
        .ok(
            c.patch(
                &format!("/work_orders/{}", own["id"].as_str().unwrap()),
                &c.member,
                json!({"customer_id": null}),
            )
            .await,
            200,
        )
        .await;
    assert_eq!(r["customer_id"], Value::Null);
}

// ---------------------------------------------------------------- T2

#[tokio::test]
async fn t2_create_child_and_its_refusals() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let wo = c.submit(&fl, "100").await;
    let wid = wo["id"].as_str().unwrap();
    let ch = c.child(&fl, "manager", wid, "impl-manager", "50").await;
    assert_eq!(ch["kind"], "work_item");
    assert_eq!(ch["state"], "in_work");
    assert_eq!(ch["depth"], 1);
    assert_eq!(ch["customer_station_id"], fl.s("manager"));
    assert_eq!(ch["current_station_id"], fl.s("impl-manager"));
    assert_eq!(c.item(wid).await["children_count"], 1);
    assert_eq!(
        c.kinds(wid).await,
        ["submitted", "committed", "created", "committed"]
    );
    let d = &c.detail(wid, "created").await[0];
    assert_eq!(d["parent_title"], "T");
    assert_eq!(d["attachment_count"], 0);
    let base = json!({"parent_id": wid, "supplying_station_id": fl.s("impl-manager"), "title": "t", "request": "r", "budget_nano": "5"});
    // Users cannot create children; other Stations' workers neither
    problem(
        &c.post("/work_items", &c.member, base.clone()).await,
        403,
        "forbidden",
    );
    // not readable by the other Station's Worker: no such reference
    assert_eq!(
        c.post("/work_items", fl.w("plan-manager"), base.clone())
            .await
            .status,
        422
    );
    // not Sent To
    for to in ["build", "manager", "plan-manager"] {
        let mut b = base.clone();
        b["supplying_station_id"] = json!(fl.s(if to == "plan-manager" { "build" } else { to }));
        if to == "plan-manager" {
            b["supplying_station_id"] = json!(fl.s("build"));
        }
        problem(
            &c.post("/work_items", fl.w("manager"), b).await,
            409,
            "invalid_state",
        );
    }
    // parent in_review
    c.ok(
        c.post(
            &format!("/work_items/{}/return", ch["id"].as_str().unwrap()),
            fl.w("impl-manager"),
            json!({"result": "x"}),
        )
        .await,
        200,
    )
    .await;
    let mut b = base.clone();
    b["parent_id"] = ch["id"].clone();
    b["supplying_station_id"] = json!(fl.s("build"));
    problem(
        &c.post("/work_items", fl.w("impl-manager"), b).await,
        409,
        "invalid_state",
    );
    // validation: attachments <= 100, URL
    let mut b = base.clone();
    b["attachments"] = json!(vec![json!({"label": "l", "url": "https://e.test/x"}); 101]);
    assert_eq!(c.post("/work_items", fl.w("manager"), b).await.status, 422);
    let mut b = base.clone();
    b["attachments"] = json!([{"label": "l", "url": "ftp://e.test"}]);
    assert_eq!(
        c.post("/work_items", fl.w("manager"), b).await.json()["errors"][0]["pointer"],
        "/attachments/0/url"
    );
    let mut b = base.clone();
    b["attachments"] = json!(vec![json!({"label": "l", "url": "https://e.test/x"}); 100]);
    let made = c
        .ok(c.post("/work_items", fl.w("manager"), b).await, 201)
        .await;
    let atts = c
        .all(
            &format!("/attachments?work_item_id={}", made["id"].as_str().unwrap()),
            &c.admin,
            30,
        )
        .await;
    assert_eq!(atts.len(), 100);
    assert!(
        atts.iter()
            .all(|a| a["attached_on"] == "create" && a["attempt"] == 1)
    );
}

// ---------------------------------------------------------------- T4 T5 T6

#[tokio::test]
async fn return_accept_reject_cycle() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let wo = c.submit(&fl, "100").await;
    let wid = wo["id"].as_str().unwrap();
    let ch = c.child(&fl, "manager", wid, "impl-manager", "50").await;
    let cid = ch["id"].as_str().unwrap();
    let (m, im) = (fl.w("manager"), fl.w("impl-manager"));
    // refusals first
    problem(
        &c.post(&format!("/work_items/{cid}/accept"), m, json!({}))
            .await,
        409,
        "invalid_state",
    );
    problem(
        &c.post(
            &format!("/work_items/{cid}/reject"),
            m,
            json!({"reason": "x"}),
        )
        .await,
        409,
        "invalid_state",
    );
    problem(
        &c.post(
            &format!("/work_items/{cid}/return"),
            m,
            json!({"result": "x"}),
        )
        .await,
        403,
        "forbidden",
    );
    assert_eq!(
        c.post(
            &format!("/work_items/{cid}/return"),
            im,
            json!({"result": ""})
        )
        .await
        .json()["errors"][0]["code"],
        "required"
    );
    assert_eq!(
        c.post(&format!("/work_items/{cid}/return"), im, json!({}))
            .await
            .json()["errors"][0]["pointer"],
        "/result"
    );
    let r = c
        .ok(c.post(&format!("/work_items/{cid}/return"), im, json!({"result": "first", "attachments": [{"label": "pr", "url": "https://e.test/1"}]})).await, 200)
        .await;
    assert_eq!(
        (r["state"].as_str(), r["result"].as_str()),
        (Some("in_review"), Some("first"))
    );
    assert_eq!(r["current_station_id"], fl.s("manager"));
    problem(
        &c.post(
            &format!("/work_items/{cid}/return"),
            im,
            json!({"result": "again"}),
        )
        .await,
        409,
        "invalid_state",
    );
    // only the customer judges
    problem(
        &c.post(&format!("/work_items/{cid}/accept"), im, json!({}))
            .await,
        403,
        "forbidden",
    );
    problem(
        &c.post(
            &format!("/work_items/{cid}/reject"),
            &c.member,
            json!({"reason": "x"}),
        )
        .await,
        403,
        "forbidden",
    );
    assert_eq!(
        c.post(&format!("/work_items/{cid}/reject"), m, json!({}))
            .await
            .json()["errors"][0]["pointer"],
        "/reason"
    );
    let rj = c
        .ok(
            c.post(
                &format!("/work_items/{cid}/reject"),
                m,
                json!({"reason": "needs tests"}),
            )
            .await,
            200,
        )
        .await;
    assert_eq!(
        (rj["state"].as_str(), rj["attempt"].as_i64()),
        (Some("in_work"), Some(2))
    );
    let rejections = c
        .all(&format!("/rejections?work_item_id={cid}"), &c.admin, 10)
        .await;
    assert_eq!(rejections.len(), 1);
    assert_eq!(
        (
            rejections[0]["reason"].as_str(),
            rejections[0]["attempt"].as_i64()
        ),
        (Some("needs tests"), Some(1))
    );
    assert_eq!(rejections[0]["actor"]["station_id"], fl.s("manager"));
    c.ok(
        c.post(
            &format!("/work_items/{cid}/return"),
            im,
            json!({"result": "second"}),
        )
        .await,
        200,
    )
    .await;
    let acc = c
        .ok(
            c.post(&format!("/work_items/{cid}/accept"), m, json!({}))
                .await,
            200,
        )
        .await;
    assert_eq!(acc["state"], "accepted");
    for r in [
        c.post(&format!("/work_items/{cid}/accept"), m, json!({}))
            .await,
        c.post(
            &format!("/work_items/{cid}/reject"),
            m,
            json!({"reason": "x"}),
        )
        .await,
        c.post(
            &format!("/work_items/{cid}/return"),
            im,
            json!({"result": "x"}),
        )
        .await,
    ] {
        problem(&r, 409, "invalid_state");
    }
    assert_eq!(
        c.kinds(wid).await,
        [
            "submitted",
            "committed",
            "created",
            "committed",
            "returned",
            "rejected",
            "returned",
            "accepted"
        ]
    );
    let rej = &c.detail(wid, "rejected").await[0];
    assert_eq!(
        (
            rej["rejected_attempt"].as_i64(),
            rej["new_attempt"].as_i64()
        ),
        (Some(1), Some(2))
    );
    let atts = c
        .all(&format!("/attachments?work_item_id={cid}"), &c.admin, 10)
        .await;
    assert_eq!(
        (
            atts[0]["label"].as_str(),
            atts[0]["attached_on"].as_str(),
            atts[0]["attempt"].as_i64()
        ),
        (Some("pr"), Some("return"), Some(1))
    );
    assert_eq!(c.item(wid).await["accepted_children_count"], 1);
}

#[tokio::test]
async fn a_user_accepts_and_rejects_the_work_order() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let wo = c.submit(&fl, "100").await;
    let wid = wo["id"].as_str().unwrap();
    let m = fl.w("manager");
    problem(
        &c.post(&format!("/work_items/{wid}/accept"), &c.member, json!({}))
            .await,
        409,
        "invalid_state",
    );
    c.ok(
        c.post(
            &format!("/work_items/{wid}/return"),
            m,
            json!({"result": "done"}),
        )
        .await,
        200,
    )
    .await;
    let item = c.item(wid).await;
    assert_eq!(item["state"], "in_review");
    assert_eq!(
        item["current_station_id"],
        Value::Null,
        "a Work Order's customer is a User"
    );
    let viewer = c.user("viewer", &ALL).await;
    problem(
        &c.post(&format!("/work_items/{wid}/accept"), &viewer, json!({}))
            .await,
        403,
        "forbidden",
    );
    problem(
        &c.post(&format!("/work_items/{wid}/accept"), m, json!({}))
            .await,
        403,
        "forbidden",
    );
    let r = c
        .ok(
            c.post(
                &format!("/work_items/{wid}/reject"),
                &c.member,
                json!({"reason": "more"}),
            )
            .await,
            200,
        )
        .await;
    assert_eq!(
        (r["state"].as_str(), r["attempt"].as_i64()),
        (Some("in_work"), Some(2))
    );
    c.ok(
        c.post(
            &format!("/work_items/{wid}/return"),
            m,
            json!({"result": "ok"}),
        )
        .await,
        200,
    )
    .await;
    // accept with no body at all
    let rep = c
        .call(
            Method::POST,
            &format!("/work_items/{wid}/accept"),
            &c.member,
            None,
        )
        .await;
    assert_eq!(c.ok(rep, 200).await["state"], "accepted");
}

// ---------------------------------------------------------------- Spend, Budget, pause, resume

#[tokio::test]
async fn spend_rolls_up_pauses_and_resumes() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let wo = c.submit(&fl, "100").await;
    let wid = wo["id"].as_str().unwrap();
    let mid = c.child(&fl, "manager", wid, "impl-manager", "1000").await;
    let leaf = c
        .child(
            &fl,
            "impl-manager",
            mid["id"].as_str().unwrap(),
            "build",
            "50",
        )
        .await;
    let (mid, leaf) = (mid["id"].as_str().unwrap(), leaf["id"].as_str().unwrap());
    let b = fl.w("build");
    let r = c
        .ok(
            c.post(
                "/spend_reports",
                b,
                json!({"work_item_id": leaf, "amount_nano": "42"}),
            )
            .await,
            201,
        )
        .await;
    assert_eq!(
        (r["amount_nano"].as_str(), r["station_id"].as_str()),
        (Some("42"), Some(fl.s("build")))
    );
    c.ok(
        c.post(
            "/spend_reports",
            b,
            json!({"work_item_id": leaf, "amount_nano": 8}),
        )
        .await,
        201,
    )
    .await;
    let l = c.item(leaf).await;
    assert_eq!(
        (l["own_spend_nano"].as_str(), l["spent_nano"].as_str()),
        (Some("50"), Some("50"))
    );
    assert_eq!(l["state"], "paused", "spent >= budget pauses");
    let m = c.item(mid).await;
    assert_eq!(
        (
            m["own_spend_nano"].as_str(),
            m["spent_nano"].as_str(),
            m["state"].as_str()
        ),
        (Some("0"), Some("50"), Some("in_work"))
    );
    assert_eq!(c.item(wid).await["spent_nano"], "50");
    // paused: cannot return or create children; may report spend; late reports are recorded
    problem(
        &c.post(
            &format!("/work_items/{leaf}/return"),
            b,
            json!({"result": "r"}),
        )
        .await,
        409,
        "invalid_state",
    );
    c.ok(
        c.post(
            "/spend_reports",
            b,
            json!({"work_item_id": leaf, "amount_nano": "60"}),
        )
        .await,
        201,
    )
    .await;
    // the Work Order (budget 100) is now over: paused too; ancestors pause leaf to root
    assert_eq!(
        (c.state(wid).await.as_str(), c.state(mid).await.as_str()),
        ("paused", "in_work")
    );
    problem(
        &c.post("/work_items", fl.w("manager"), json!({"parent_id": wid, "supplying_station_id": fl.s("impl-manager"), "title": "t", "request": "r", "budget_nano": "5"})).await,
        409,
        "invalid_state",
    );
    // zero or negative spend
    for bad in ["0", "-5"] {
        assert_eq!(
            c.post(
                "/spend_reports",
                b,
                json!({"work_item_id": leaf, "amount_nano": bad})
            )
            .await
            .status,
            422
        );
    }
    problem(
        &c.post(
            "/spend_reports",
            fl.w("impl-manager"),
            json!({"work_item_id": leaf, "amount_nano": "1"}),
        )
        .await,
        403,
        "forbidden",
    );
    problem(
        &c.post(
            "/spend_reports",
            &c.member,
            json!({"work_item_id": leaf, "amount_nano": "1"}),
        )
        .await,
        403,
        "forbidden",
    );
    // Budget increase resumes (the customer Station of the leaf is impl-manager)
    let r = c
        .ok(
            c.post(
                &format!("/work_items/{leaf}/budget_changes"),
                fl.w("impl-manager"),
                json!({"delta_nano": "1000"}),
            )
            .await,
            200,
        )
        .await;
    assert_eq!(
        (r["state"].as_str(), r["budget_nano"].as_str()),
        (Some("in_work"), Some("1050"))
    );
    assert_eq!(c.state(wid).await, "paused");
    c.ok(
        c.post(
            &format!("/work_items/{wid}/budget_changes"),
            &c.member,
            json!({"delta_nano": "10000"}),
        )
        .await,
        200,
    )
    .await;
    assert_eq!(c.state(wid).await, "in_work");
    let kinds = c.kinds(wid).await;
    for k in ["spend_reported", "paused", "resumed", "budget_changed"] {
        assert!(kinds.iter().any(|x| x == k), "{k} in {kinds:?}");
    }
    let paused = c
        .events(wid)
        .await
        .into_iter()
        .filter(|e| e.0 == "paused")
        .map(|e| e.1)
        .collect::<Vec<_>>();
    assert_eq!(
        paused,
        [leaf.to_owned(), wid.to_owned()],
        "leaf before the Work Order; mid never paused"
    );
    let spends = c
        .all(&format!("/spend_reports?work_item_id={leaf}"), &c.admin, 1)
        .await;
    assert_eq!(spends.len(), 3);
}

#[tokio::test]
async fn change_budget_rules() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let wo = c.submit(&fl, "100").await;
    let wid = wo["id"].as_str().unwrap();
    let ch = c.child(&fl, "manager", wid, "impl-manager", "100").await;
    let cid = ch["id"].as_str().unwrap();
    let r = c
        .ok(
            c.post(
                &format!("/work_items/{cid}/budget_changes"),
                &c.member,
                json!({"delta_nano": "-40"}),
            )
            .await,
            200,
        )
        .await;
    assert_eq!(r["budget_nano"], "60");
    let e = &c.detail(wid, "budget_changed").await[0];
    assert_eq!(
        *e,
        json!({"delta_nano": "-40", "old_nano": "100", "new_nano": "60"})
    );
    let r = c
        .post(
            &format!("/work_items/{cid}/budget_changes"),
            fl.w("manager"),
            json!({"delta_nano": "-60"}),
        )
        .await;
    problem(&r, 409, "invalid_state");
    assert_eq!(r.json()["errors"][0]["pointer"], "/delta_nano");
    problem(
        &c.post(
            &format!("/work_items/{cid}/budget_changes"),
            fl.w("impl-manager"),
            json!({"delta_nano": "1"}),
        )
        .await,
        403,
        "forbidden",
    );
    problem(
        &c.post(
            &format!("/work_items/{cid}/budget_changes"),
            fl.w("plan-manager"),
            json!({"delta_nano": "1"}),
        )
        .await,
        404,
        "not_found",
    );
    for bad in [json!("1.5"), json!("0"), json!(0)] {
        assert_eq!(
            c.post(
                &format!("/work_items/{cid}/budget_changes"),
                &c.member,
                json!({"delta_nano": bad})
            )
            .await
            .status,
            422
        );
    }
    // i64 bounds
    let big = c.submit(&fl, "9223372036854775807").await;
    let r = c
        .post(
            &format!("/work_items/{}/budget_changes", big["id"].as_str().unwrap()),
            &c.member,
            json!({"delta_nano": "1"}),
        )
        .await;
    assert_eq!(r.status, 422);
    assert_eq!(r.json()["errors"][0]["code"], "out_of_range");
    // accepted: no more changes
    c.ok(
        c.post(
            &format!("/work_items/{cid}/return"),
            fl.w("impl-manager"),
            json!({"result": "r"}),
        )
        .await,
        200,
    )
    .await;
    c.ok(
        c.post(
            &format!("/work_items/{cid}/accept"),
            fl.w("manager"),
            json!({}),
        )
        .await,
        200,
    )
    .await;
    problem(
        &c.post(
            &format!("/work_items/{cid}/budget_changes"),
            &c.member,
            json!({"delta_nano": "1"}),
        )
        .await,
        409,
        "invalid_state",
    );
}

#[tokio::test]
async fn spend_that_would_overflow_is_refused_and_changes_nothing() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let wo = c.submit(&fl, "9223372036854775807").await;
    let wid = wo["id"].as_str().unwrap();
    let m = fl.w("manager");
    c.ok(
        c.post(
            "/spend_reports",
            m,
            json!({"work_item_id": wid, "amount_nano": "9223372036854775800"}),
        )
        .await,
        201,
    )
    .await;
    let r = c
        .post(
            "/spend_reports",
            m,
            json!({"work_item_id": wid, "amount_nano": "100"}),
        )
        .await;
    assert_eq!(r.status, 422);
    assert_eq!(r.json()["errors"][0]["pointer"], "/amount_nano");
    let after = c.item(wid).await;
    assert_eq!(
        (
            after["spent_nano"].as_str(),
            after["own_spend_nano"].as_str()
        ),
        (Some("9223372036854775800"), Some("9223372036854775800"))
    );
    assert_eq!(
        c.all(&format!("/spend_reports?work_item_id={wid}"), &c.admin, 10)
            .await
            .len(),
        1
    );
}

#[tokio::test]
async fn spend_reports_keep_the_tokens_and_the_model_as_given() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let wo = c.submit(&fl, "100").await;
    let wid = wo["id"].as_str().unwrap();
    let m = fl.w("manager");
    let r = c
        .made(
            "/spend_reports",
            m,
            json!({"work_item_id": wid, "amount_nano": "10", "input_tokens": 1200, "output_tokens": 300,
                   "cache_read_tokens": 5000, "cache_write_tokens": 0, "model": "model-x"}),
        )
        .await;
    assert_eq!(
        [
            &r["input_tokens"],
            &r["output_tokens"],
            &r["cache_read_tokens"],
            &r["cache_write_tokens"],
            &r["model"]
        ],
        [
            &json!(1200),
            &json!(300),
            &json!(5000),
            &json!(0),
            &json!("model-x")
        ]
    );
    let bare = c
        .made(
            "/spend_reports",
            m,
            json!({"work_item_id": wid, "amount_nano": "5"}),
        )
        .await;
    for k in [
        "input_tokens",
        "output_tokens",
        "cache_read_tokens",
        "cache_write_tokens",
        "model",
    ] {
        assert_eq!(bare[k], Value::Null, "{k}");
    }
    let listed = c
        .all(&format!("/spend_reports?work_item_id={wid}"), &c.admin, 10)
        .await;
    assert_eq!(listed.len(), 2);
    assert_eq!(listed[0]["input_tokens"], 1200);
    assert_eq!(listed[0]["model"], "model-x");
    assert_eq!(listed[1]["model"], Value::Null);
    assert_eq!(
        c.item(wid).await["own_spend_nano"].as_str(),
        Some("15"),
        "the tokens change no sum"
    );
    // a bad extra is not kept, the report is filed all the same
    let r = c
        .made(
            "/spend_reports",
            m,
            json!({"work_item_id": wid, "amount_nano": "1", "output_tokens": -1, "input_tokens": 7, "model": ""}),
        )
        .await;
    assert_eq!(
        [&r["output_tokens"], &r["input_tokens"], &r["model"]],
        [&Value::Null, &json!(7), &Value::Null]
    );
    let long = "m".repeat(300);
    let r = c
        .made(
            "/spend_reports",
            m,
            json!({"work_item_id": wid, "amount_nano": "1", "model": long}),
        )
        .await;
    assert_eq!(r["model"].as_str().map(str::len), Some(200));
    assert_eq!(c.item(wid).await["own_spend_nano"].as_str(), Some("17"));
}

#[tokio::test]
async fn the_supplier_keeps_a_transcript_that_its_readers_read_by_attempt() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let wo = c.submit(&fl, "100").await;
    let wid = wo["id"].as_str().unwrap();
    let ch = c.child(&fl, "manager", wid, "impl-manager", "50").await;
    let cid = ch["id"].as_str().unwrap();
    let (m, im) = (fl.w("manager"), fl.w("impl-manager"));
    let path = format!("/work_items/{cid}/transcript");
    let parts = format!("/work_items/{cid}/transcript_parts");

    let empty = c.get(&path, &c.admin).await;
    assert_eq!(empty.status, 200);
    assert!(empty.body.is_empty());
    assert_eq!(
        empty.header("content-type"),
        "application/x-ndjson; charset=utf-8"
    );

    problem(
        &c.post(&parts, m, json!({"turn": 1, "jsonl": "{}\n"})).await,
        403,
        "forbidden",
    );
    problem(
        &c.post(&parts, &c.admin, json!({"turn": 1, "jsonl": "{}\n"}))
            .await,
        403,
        "forbidden",
    );
    let r = c
        .post(&parts, im, json!({"turn": -1, "jsonl": "{}\n"}))
        .await;
    assert_eq!(r.status, 422);
    assert_eq!(r.json()["errors"][0]["pointer"], "/turn");
    let r = c.post(&parts, im, json!({"turn": 1, "jsonl": ""})).await;
    assert_eq!(r.json()["errors"][0]["pointer"], "/jsonl");
    let big = "x".repeat(1_048_577);
    let r = c.post(&parts, im, json!({"turn": 1, "jsonl": big})).await;
    assert_eq!(r.status, 422);
    assert_eq!(r.json()["errors"][0]["code"], "too_long");

    let one = c
        .made(&parts, im, json!({"turn": 1, "jsonl": "{\"n\":1}\n"}))
        .await;
    assert_eq!(
        [&one["kind"], &one["attempt"], &one["turn"], &one["size"]],
        [&json!("transcript_part"), &json!(1), &json!(1), &json!(8)]
    );
    c.made(&parts, im, json!({"turn": 2, "jsonl": "{\"n\":2}\n"}))
        .await;
    c.ok(
        c.post(
            &format!("/work_items/{cid}/return"),
            im,
            json!({"result": "first"}),
        )
        .await,
        200,
    )
    .await;
    c.ok(
        c.post(
            &format!("/work_items/{cid}/reject"),
            m,
            json!({"reason": "again"}),
        )
        .await,
        200,
    )
    .await;
    let three = c
        .made(&parts, im, json!({"turn": 3, "jsonl": "{\"n\":3}\n"}))
        .await;
    assert_eq!(three["attempt"], 2);
    assert!(three["seq"].as_i64() > one["seq"].as_i64());

    let all = c.get(&path, &c.member).await;
    assert_eq!(all.status, 200, "a Member reads it");
    assert_eq!(
        String::from_utf8(all.body).unwrap(),
        "{\"kind\":\"attempt\",\"attempt\":1}\n{\"n\":1}\n{\"n\":2}\n\
         {\"kind\":\"attempt\",\"attempt\":2}\n{\"n\":3}\n"
    );
    let first = c.get(&format!("{path}?attempt=1"), &c.admin).await;
    assert_eq!(
        String::from_utf8(first.body).unwrap(),
        "{\"n\":1}\n{\"n\":2}\n"
    );
    let second = c.get(&format!("{path}?attempt=2"), &c.admin).await;
    assert_eq!(second.status, 200);
    assert_eq!(String::from_utf8(second.body).unwrap(), "{\"n\":3}\n");
    assert_eq!(
        c.get(&format!("{path}?attempt=x"), &c.admin).await.status,
        422
    );
    assert_eq!(
        c.get(
            &format!("/work_items/{}/transcript", Uuid::now_v7()),
            &c.admin
        )
        .await
        .status,
        404
    );
    assert!(
        !c.kinds(wid).await.iter().any(|k| k.contains("transcript")),
        "no History Event"
    );
}

#[tokio::test]
async fn only_the_customer_station_worker_reads_a_transcript() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let wo = c.submit(&fl, "100").await;
    let wid = wo["id"].as_str().unwrap();
    let ch = c.child(&fl, "manager", wid, "impl-manager", "50").await;
    let cid = ch["id"].as_str().unwrap();
    // a verifier of the item, and a sub-item the supplier requested
    c.made("/work_items", fl.w("manager"), json!({"parent_id": wid, "supplying_station_id": fl.s("plan-manager"), "title": "v", "request": "r", "budget_nano": "5", "verifies_ids": [cid]}))
        .await;
    c.child(&fl, "impl-manager", cid, "build", "5").await;
    c.made(
        &format!("/work_items/{cid}/transcript_parts"),
        fl.w("impl-manager"),
        json!({"turn": 1, "jsonl": "{\"secret\":1}\n"}),
    )
    .await;
    let path = format!("/work_items/{cid}/transcript");
    // the customer Station reads it as sent
    let r = c.get(&path, fl.w("manager")).await;
    assert_eq!(r.status, 200);
    assert!(String::from_utf8_lossy(&r.body).contains("{\"secret\":1}\n"));
    // the supplier, a verifier, a Station of the item's Work Order, a Station apart: refused
    for station in ["impl-manager", "plan-manager", "build", "review"] {
        problem(&c.get(&path, fl.w(station)).await, 403, "forbidden");
    }
    // the Work Order's own transcript: its customer is a User, so no Station Worker reads it
    for station in ["manager", "impl-manager", "plan-manager"] {
        problem(
            &c.get(&format!("/work_items/{wid}/transcript"), fl.w(station))
                .await,
            403,
            "forbidden",
        );
    }
    // a customer Station's Worker reads only what it ordered
    let g = c.child(&fl, "impl-manager", cid, "build", "5").await;
    let gpath = format!("/work_items/{}/transcript", g["id"].as_str().unwrap());
    assert_eq!(c.get(&gpath, fl.w("impl-manager")).await.status, 200);
    for station in ["manager", "build", "plan-manager"] {
        problem(&c.get(&gpath, fl.w(station)).await, 403, "forbidden");
    }
    assert_eq!(c.get(&path, &c.member).await.status, 200);
}

#[tokio::test]
async fn a_part_sent_again_is_kept_once_and_names_its_attempt() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let wo = c.submit(&fl, "100").await;
    let wid = wo["id"].as_str().unwrap();
    let ch = c.child(&fl, "manager", wid, "impl-manager", "50").await;
    let cid = ch["id"].as_str().unwrap();
    let im = fl.w("impl-manager");
    let file = Uuid::now_v7();
    let parts = format!("/work_items/{cid}/transcript_parts");
    let one = c
        .made(
            &format!("{parts}?file={file}&from=0"),
            im,
            json!({"turn": 1, "jsonl": "a\n"}),
        )
        .await;
    let again = c
        .made(
            &format!("{parts}?file={file}&from=0"),
            im,
            json!({"turn": 1, "jsonl": "a\n"}),
        )
        .await;
    assert_eq!(one["seq"], again["seq"]);
    c.made(
        &format!("{parts}?file={file}&from=2"),
        im,
        json!({"turn": 2, "jsonl": "b\n"}),
    )
    .await;
    // an attempt the item has not reached is the item's; one it has is kept as named
    let ahead = c
        .made(
            &format!("{parts}?attempt=9"),
            im,
            json!({"turn": 3, "jsonl": "c\n"}),
        )
        .await;
    assert_eq!(ahead["attempt"], 1);
    let text = c
        .get(&format!("/work_items/{cid}/transcript?attempt=1"), &c.admin)
        .await;
    assert_eq!(String::from_utf8(text.body).unwrap(), "a\nb\nc\n");
}

#[tokio::test]
async fn a_transcript_stops_at_64_mb_with_one_cut_line() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let wo = c.submit(&fl, "100").await;
    let wid = wo["id"].as_str().unwrap();
    let ch = c.child(&fl, "manager", wid, "impl-manager", "50").await;
    let cid = ch["id"].as_str().unwrap();
    let im = fl.w("impl-manager");
    let parts = format!("/work_items/{cid}/transcript_parts");
    let line = format!("{}\n", "x".repeat(1_048_575));
    for i in 0..66 {
        let r = c.post(&parts, im, json!({"turn": 1, "jsonl": line})).await;
        assert_eq!(r.status, 201, "part {i}");
    }
    let text = c
        .get(&format!("/work_items/{cid}/transcript"), &c.admin)
        .await;
    let text = String::from_utf8(text.body).unwrap();
    assert_eq!(text.matches("\"kind\":\"cut\"").count(), 1);
    assert_eq!(text.matches('x').count(), 64 * 1_048_575);
    assert!(text.ends_with("transcript over 64 MB\"}\n"));
}

// ---------------------------------------------------------------- Work Order fields

#[tokio::test]
async fn work_order_fields_change_with_old_and_new_in_history() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let wo = c.submit(&fl, "10").await;
    let wid = wo["id"].as_str().unwrap();
    let o = c.made("/outcomes", &c.member, json!({"name": "O"})).await;
    let p = format!("/work_orders/{wid}");
    let r = c
        .ok(
            c.patch(
                &p,
                &c.member,
                json!({"outcome_id": o["id"], "due_on": "2031-02-03"}),
            )
            .await,
            200,
        )
        .await;
    assert_eq!(
        (r["outcome_id"].clone(), r["due_on"].as_str()),
        (o["id"].clone(), Some("2031-02-03"))
    );
    // no change: still 200, no event
    c.ok(
        c.patch(&p, &c.member, json!({"due_on": "2031-02-03"}))
            .await,
        200,
    )
    .await;
    let r = c
        .ok(c.patch(&p, &c.member, json!({"due_on": null})).await, 200)
        .await;
    assert_eq!(r["due_on"], Value::Null);
    let ev = c.detail(wid, "work_order_changed").await;
    let t: Vec<(String, Value, Value)> = ev
        .iter()
        .map(|d| {
            (
                d["field"].as_str().unwrap().into(),
                d["old"].clone(),
                d["new"].clone(),
            )
        })
        .collect();
    assert_eq!(
        t,
        [
            ("outcome_id".to_owned(), Value::Null, o["id"].clone()),
            ("due_on".to_owned(), Value::Null, json!("2031-02-03")),
            ("due_on".to_owned(), json!("2031-02-03"), Value::Null),
        ]
    );
    for f in [
        "title",
        "request",
        "acceptance",
        "floor_id",
        "floor_revision_id",
        "budget_nano",
    ] {
        assert_eq!(
            c.patch(&p, &c.member, json!({f: "x"})).await.status,
            422,
            "{f}"
        );
    }
    assert_eq!(c.patch(&p, &c.member, json!({})).await.status, 422);
    assert_eq!(
        c.patch(&p, &c.member, json!({"due_on": "2031-13-45"}))
            .await
            .status,
        422
    );
    assert_eq!(
        c.patch(
            &p,
            &c.member,
            json!({"outcome_id": Uuid::now_v7().to_string()})
        )
        .await
        .json()["errors"][0]["code"],
        "invalid_reference"
    );
    problem(
        &c.patch(&p, fl.w("manager"), json!({"due_on": "2031-01-01"}))
            .await,
        403,
        "forbidden",
    );
    let viewer = c.user("viewer", &ALL).await;
    problem(
        &c.patch(&p, &viewer, json!({"due_on": "2031-01-01"})).await,
        403,
        "forbidden",
    );
    // allowed in any State, accepted included
    c.ok(
        c.post(
            &format!("/work_items/{wid}/return"),
            fl.w("manager"),
            json!({"result": "r"}),
        )
        .await,
        200,
    )
    .await;
    c.ok(
        c.post(&format!("/work_items/{wid}/accept"), &c.member, json!({}))
            .await,
        200,
    )
    .await;
    c.ok(
        c.patch(&p, &c.member, json!({"due_on": "2040-01-01"}))
            .await,
        200,
    )
    .await;
}

// ---------------------------------------------------------------- verifies

#[tokio::test]
async fn verifies_rules() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let wo = c.submit(&fl, "100").await;
    let wid = wo["id"].as_str().unwrap();
    let c1 = c.child(&fl, "manager", wid, "impl-manager", "5").await;
    let c1id = c1["id"].as_str().unwrap();
    let ok = c
        .made("/work_items", fl.w("manager"), json!({"parent_id": wid, "supplying_station_id": fl.s("plan-manager"), "title": "v", "request": "r", "budget_nano": "5", "verifies_ids": [c1id]}))
        .await;
    assert_eq!(ok["verifies_ids"], json!([c1id]));
    assert_eq!(c.state(c1id).await, "in_work");
    // requested by impl-manager, not by manager
    let sub = c.child(&fl, "impl-manager", c1id, "build", "5").await;
    let bad = |v: &str| json!({"parent_id": wid, "supplying_station_id": fl.s("impl-manager"), "title": "v", "request": "r", "budget_nano": "5", "verifies_ids": [v]});
    // `sub` is not readable by the manager (supplied by build, requested by impl-manager)
    assert_eq!(
        c.post(
            "/work_items",
            fl.w("manager"),
            bad(sub["id"].as_str().unwrap())
        )
        .await
        .status,
        422
    );

    // another Work Order
    let other = c.submit(&fl, "100").await;
    let oc = c
        .child(
            &fl,
            "manager",
            other["id"].as_str().unwrap(),
            "impl-manager",
            "5",
        )
        .await;
    problem(
        &c.post(
            "/work_items",
            fl.w("manager"),
            bad(oc["id"].as_str().unwrap()),
        )
        .await,
        409,
        "invalid_state",
    );
    // a Work Order verifies nothing; unknown ids are invalid references
    problem(
        &c.post("/work_items", fl.w("manager"), bad(wid)).await,
        409,
        "invalid_state",
    );
    let r = c
        .post(
            "/work_items",
            fl.w("manager"),
            bad(&Uuid::now_v7().to_string()),
        )
        .await;
    assert_eq!(r.status, 422);
    assert_eq!(r.json()["errors"][0]["code"], "invalid_reference");
    let found = c
        .all(&format!("/work_items?verifies_id={c1id}"), &c.admin, 10)
        .await;
    assert_eq!(found.len(), 1);
    assert_eq!(found[0]["id"], ok["id"]);
}

// ---------------------------------------------------------------- reads, visibility, order

#[tokio::test]
async fn station_workers_read_only_what_they_may_and_lists_have_a_total_order() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let w1 = c.submit(&fl, "100").await;
    let w2 = c.submit(&fl, "100").await;
    let (w1id, w2id) = (w1["id"].as_str().unwrap(), w2["id"].as_str().unwrap());
    let a = c.child(&fl, "manager", w1id, "impl-manager", "5").await;
    let g = c
        .child(&fl, "impl-manager", a["id"].as_str().unwrap(), "build", "5")
        .await;
    let b = c.child(&fl, "manager", w1id, "plan-manager", "5").await;
    // order: Work Orders newest first, across pages of 1
    let ids: Vec<String> = c
        .all("/work_orders", &c.admin, 1)
        .await
        .iter()
        .map(|x| x["id"].as_str().unwrap().to_owned())
        .collect();
    assert_eq!(ids, [w2id, w1id]);
    // tree order is depth-first, across pages of 1; roots are Work Orders
    let tree = c
        .all(
            &format!("/work_items?work_order_id={w1id}&order=tree"),
            &c.admin,
            1,
        )
        .await;
    let got: Vec<&str> = tree.iter().map(|x| x["id"].as_str().unwrap()).collect();
    assert_eq!(
        got,
        [
            w1id,
            a["id"].as_str().unwrap(),
            g["id"].as_str().unwrap(),
            b["id"].as_str().unwrap()
        ]
    );
    assert_eq!(tree[0]["kind"], "work_order");
    assert_eq!(tree[0]["descendants_count"], 3);
    assert_eq!(tree[1]["kind"], "work_item");
    let created = c
        .all(&format!("/work_items?work_order_id={w1id}"), &c.admin, 2)
        .await;
    assert_eq!(created.len(), 4);
    // a cursor of another filter is refused
    let first = c
        .ok(c.get("/work_items?limit=1", &c.admin).await, 200)
        .await;
    let cur = first["next_cursor"].as_str().unwrap();
    assert_eq!(
        c.get(
            &format!("/work_items?state=in_review&after={cur}"),
            &c.admin
        )
        .await
        .status,
        400
    );
    assert_eq!(c.get("/work_items?state=bogus", &c.admin).await.status, 422);
    // filters
    assert_eq!(
        c.all(&format!("/work_items?parent_id={w1id}"), &c.admin, 10)
            .await
            .len(),
        2
    );
    assert_eq!(
        c.all(
            &format!("/work_items?supplying_station_id={}", fl.s("build")),
            &c.admin,
            10
        )
        .await
        .len(),
        1
    );
    assert_eq!(
        c.all(
            &format!("/work_items?current_station_id={}", fl.s("manager")),
            &c.admin,
            10
        )
        .await
        .len(),
        2
    );
    assert_eq!(
        c.all("/work_orders?state=accepted", &c.admin, 10)
            .await
            .len(),
        0
    );
    // visibility of Station Workers: supplies or requested
    let build = fl.w("build");
    assert_eq!(
        c.get(&format!("/work_items/{}", g["id"].as_str().unwrap()), build)
            .await
            .status,
        200
    );
    assert_eq!(
        c.get(&format!("/work_items/{}", a["id"].as_str().unwrap()), build)
            .await
            .status,
        404
    );
    assert_eq!(
        c.get(&format!("/work_orders/{w1id}"), build).await.status,
        200,
        "domain §8.2: the Work Order of an item it reads"
    );
    let seen = c.all("/work_items", build, 10).await;
    assert_eq!(seen.len(), 1);
    assert_eq!(c.all("/work_orders", build, 10).await.len(), 0);
    let impl_seen = c.all("/work_items", fl.w("impl-manager"), 10).await;
    assert_eq!(impl_seen.len(), 2, "supplies a, requested g");
    // plan-manager sees b only; spend reports of unreadable items are omitted
    c.ok(
        c.post(
            "/spend_reports",
            build,
            json!({"work_item_id": g["id"], "amount_nano": "1"}),
        )
        .await,
        201,
    )
    .await;
    assert_eq!(
        c.all("/spend_reports", fl.w("plan-manager"), 10)
            .await
            .len(),
        0
    );
    assert_eq!(c.all("/spend_reports", build, 10).await.len(), 1);
    assert_eq!(
        c.all(
            &format!("/spend_reports?work_item_id={}", g["id"].as_str().unwrap()),
            &c.admin,
            10
        )
        .await
        .len(),
        1
    );
    // viewer reads, but a token without `read` does not
    let viewer = c.user("viewer", &[Scope::Read]).await;
    assert_eq!(c.get("/work_orders", &viewer).await.status, 200);
    let nr = c.user("viewer", &[Scope::Work]).await;
    assert_eq!(c.get("/work_orders", &nr).await.status, 403);
    assert_eq!(c.get("/work_orders", "bogus").await.status, 401);
    let _ = b;
}

// ---------------------------------------------------------------- idempotency

#[tokio::test]
async fn every_work_write_is_idempotent() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let body = json!({"floor_id": fl.id, "title": "once", "request": "r", "budget_nano": "100"});
    let r1 = c
        .call_key(
            Method::POST,
            "/work_orders",
            &c.member,
            Some(body.clone()),
            "kk",
        )
        .await;
    let r2 = c
        .call_key(
            Method::POST,
            "/work_orders",
            &c.member,
            Some(body.clone()),
            "kk",
        )
        .await;
    assert_eq!((r1.status.as_u16(), r2.status.as_u16()), (201, 201));
    assert_eq!(r1.json()["id"], r2.json()["id"]);
    assert_eq!(r2.header("idempotent-replayed"), "true");
    let mut other = body.clone();
    other["title"] = json!("other");
    problem(
        &c.call_key(Method::POST, "/work_orders", &c.member, Some(other), "kk")
            .await,
        422,
        "idempotency_key_reused",
    );
    assert_eq!(c.all("/work_orders", &c.admin, 10).await.len(), 1);
    let wid = r1.json()["id"].as_str().unwrap().to_owned();
    c.commit(&fl, "manager", &wid).await;
    // create
    let cb = json!({"parent_id": wid, "supplying_station_id": fl.s("impl-manager"), "title": "c", "request": "r", "budget_nano": "5"});
    let m = fl.w("manager");
    let a = c
        .call_key(Method::POST, "/work_items", m, Some(cb.clone()), "c1")
        .await;
    let b = c
        .call_key(Method::POST, "/work_items", m, Some(cb), "c1")
        .await;
    assert_eq!(a.json()["id"], b.json()["id"]);
    let cid = a.json()["id"].as_str().unwrap().to_owned();
    c.commit(&fl, "impl-manager", &cid).await;
    // return, replayed after the state changed, is a replay and not a 409
    let im = fl.w("impl-manager");
    for _ in 0..2 {
        let r = c
            .call_key(
                Method::POST,
                &format!("/work_items/{cid}/return"),
                im,
                Some(json!({"result": "x"})),
                "r1",
            )
            .await;
        assert_eq!(r.status, 200);
    }
    for _ in 0..2 {
        assert_eq!(
            c.call_key(
                Method::POST,
                &format!("/work_items/{cid}/accept"),
                m,
                Some(json!({})),
                "a1"
            )
            .await
            .status,
            200
        );
    }
    // a refusal is replayed as the same refusal
    for _ in 0..2 {
        problem(
            &c.call_key(
                Method::POST,
                &format!("/work_items/{cid}/reject"),
                m,
                Some(json!({"reason": "x"})),
                "j1",
            )
            .await,
            409,
            "invalid_state",
        );
    }
    // budget and spend charge once
    let bpath = format!("/work_items/{wid}/budget_changes");
    for _ in 0..2 {
        c.call_key(
            Method::POST,
            &bpath,
            &c.member,
            Some(json!({"delta_nano": "7"})),
            "b1",
        )
        .await;
    }
    assert_eq!(c.item(&wid).await["budget_nano"], "107");
    let sp = |k: &'static str| {
        c.call_key(
            Method::POST,
            "/spend_reports",
            m,
            Some(json!({"work_item_id": wid, "amount_nano": "9"})),
            k,
        )
    };
    for _ in 0..3 {
        assert_eq!(sp("s1").await.status, 201);
    }
    assert_eq!(c.item(&wid).await["spent_nano"], "9");
    // PATCH
    for _ in 0..2 {
        c.call_key(
            Method::PATCH,
            &format!("/work_orders/{wid}"),
            &c.member,
            Some(json!({"due_on": "2035-05-05"})),
            "p1",
        )
        .await;
    }
    assert_eq!(c.detail(&wid, "work_order_changed").await.len(), 1);
    let k = c.kinds(&wid).await;
    assert_eq!(k.iter().filter(|x| *x == "returned").count(), 1);
    assert_eq!(k.iter().filter(|x| *x == "accepted").count(), 1);
    let no_key = c
        .app
        .request(
            Method::POST,
            "/rest/v1/spend_reports",
            &[
                ("authorization", &format!("Bearer {m}")),
                ("content-type", "application/json"),
            ],
            Some("{}"),
        )
        .await;
    problem(&no_key, 400, "idempotency_key_required");
}

// ---------------------------------------------------------------- OpenAPI

#[tokio::test]
async fn openapi_lists_every_work_endpoint_with_bearer_security() {
    let c = Ctx::new().await;
    let doc: Value = c.app.get("/rest/v1/openapi.json").await.json();
    let expect = [
        ("get", "/work_orders"),
        ("post", "/work_orders"),
        ("get", "/work_orders/{id}"),
        ("patch", "/work_orders/{id}"),
        ("get", "/work_items"),
        ("post", "/work_items"),
        ("get", "/work_items/{id}"),
        ("post", "/work_items/{id}/commit"),
        ("post", "/work_items/{id}/push_back"),
        ("post", "/work_items/{id}/amend"),
        ("patch", "/floor_revisions/{id}"),
        ("post", "/work_items/{id}/return"),
        ("post", "/work_items/{id}/accept"),
        ("post", "/work_items/{id}/reject"),
        ("post", "/work_items/{id}/cancel"),
        ("post", "/work_items/{id}/budget_changes"),
        ("get", "/rejections"),
        ("get", "/attachments"),
        ("get", "/spend_reports"),
        ("post", "/spend_reports"),
        ("post", "/work_items/{id}/transcript_parts"),
        ("get", "/work_items/{id}/transcript"),
    ];
    for (m, p) in expect {
        let op = &doc["paths"][p][m];
        assert!(op.is_object(), "{m} {p}");
        assert_eq!(op["security"], json!([{"bearer": []}]), "{m} {p}");
        assert!(op["responses"]["default"].is_object(), "{m} {p} default");
    }
    let d = doc["paths"]["/work_orders"]["post"]["description"]
        .as_str()
        .unwrap();
    assert!(d.contains("Service Account"), "ADR-0015 is documented");
    assert!(doc["components"]["schemas"]["SubmittedBy"].is_object());
    let sb = serde_json::to_string(&doc["components"]["schemas"]["WorkOrderOut"]).unwrap();
    assert!(
        sb.contains("submitted_by") && sb.contains("ADR-0015"),
        "{sb}"
    );
}

// ---------------------------------------------------------------- concurrency

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn parallel_spend_reports_on_one_tree_sum_exactly() {
    let c = Ctx::new().await;
    let fl = Arc::new(c.floor().await);
    let big = "9000000000000";
    let wo = c.submit(&fl, big).await;
    let wid = wo["id"].as_str().unwrap().to_owned();
    let mid = c.child(&fl, "manager", &wid, "impl-manager", big).await;
    let mid = mid["id"].as_str().unwrap().to_owned();
    let mut leaves = Vec::new();
    for _ in 0..3 {
        leaves.push(
            c.child(&fl, "impl-manager", &mid, "build", big).await["id"]
                .as_str()
                .unwrap()
                .to_owned(),
        );
    }
    let mut tasks = Vec::new();
    for leaf in leaves.iter().cycle().take(6) {
        let (c, fl, leaf) = (c.clone(), fl.clone(), leaf.clone());
        tasks.push(tokio::spawn(async move {
            for _ in 0..10 {
                let r = c
                    .post(
                        "/spend_reports",
                        fl.w("build"),
                        json!({"work_item_id": leaf, "amount_nano": "7"}),
                    )
                    .await;
                assert_eq!(r.status, 201, "{}", String::from_utf8_lossy(&r.body));
            }
        }));
    }
    // an upward spender on the middle item contends for the same ancestors
    {
        let (c, fl, mid) = (c.clone(), fl.clone(), mid.clone());
        tasks.push(tokio::spawn(async move {
            for _ in 0..10 {
                assert_eq!(
                    c.post(
                        "/spend_reports",
                        fl.w("impl-manager"),
                        json!({"work_item_id": mid, "amount_nano": "1"})
                    )
                    .await
                    .status,
                    201
                );
            }
        }));
    }
    for t in tasks {
        t.await.unwrap();
    }
    assert_eq!(c.item(&wid).await["spent_nano"], (7 * 60 + 10).to_string());
    assert_eq!(c.item(&mid).await["spent_nano"], (7 * 60 + 10).to_string());
    assert_eq!(c.item(&mid).await["own_spend_nano"], "10");
    for l in &leaves {
        assert_eq!(c.item(l).await["own_spend_nano"], (7 * 20).to_string());
    }
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn history_seq_has_no_gaps_under_concurrent_writers() {
    let c = Ctx::new().await;
    let fl = Arc::new(c.floor().await);
    let mut tasks = Vec::new();
    for _ in 0..4 {
        let (c, fl) = (c.clone(), fl.clone());
        tasks.push(tokio::spawn(async move {
            let wo = c.submit(&fl, "50").await;
            let wid = wo["id"].as_str().unwrap().to_owned();
            let mid = c.child(&fl, "manager", &wid, "impl-manager", "50").await["id"]
                .as_str()
                .unwrap()
                .to_owned();
            for _ in 0..3 {
                let l = c.child(&fl, "impl-manager", &mid, "build", "5").await["id"]
                    .as_str()
                    .unwrap()
                    .to_owned();
                let _ = c
                    .post(
                        "/spend_reports",
                        fl.w("build"),
                        json!({"work_item_id": l, "amount_nano": "5"}),
                    )
                    .await;
                let _ = c
                    .post(
                        &format!("/work_items/{l}/return"),
                        fl.w("build"),
                        json!({"result": "r"}),
                    )
                    .await;
                let _ = c
                    .post(
                        &format!("/work_items/{l}/reject"),
                        fl.w("impl-manager"),
                        json!({"reason": "x"}),
                    )
                    .await;
                let _ = c
                    .post(
                        &format!("/work_items/{l}/budget_changes"),
                        &c.member,
                        json!({"delta_nano": "3"}),
                    )
                    .await;
            }
            let _ = c
                .post(
                    "/work_items/nope/budget_changes",
                    &c.member,
                    json!({"delta_nano": "1"}),
                )
                .await;
        }));
    }
    for t in tasks {
        t.await.unwrap();
    }
    let seqs: Vec<i64> = sqlx::query_scalar("SELECT seq FROM history_events ORDER BY seq")
        .fetch_all(&c.app.db.pool)
        .await
        .unwrap();
    assert!(seqs.len() > 20, "{}", seqs.len());
    assert_eq!(seqs, (1..=seqs.len() as i64).collect::<Vec<_>>());
}

// ---------------------------------------------------------------- review fixes (S1–S4)

/// S2b: after a Rejection the System Actor pauses the item if spent >= budget (`paused` follows `rejected`); an
/// ancestor that is `in_work` cannot be over budget, because every Spend Report and Budget change already paused it.
#[tokio::test]
async fn reject_pauses_an_item_that_is_over_budget() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let wo = c.submit(&fl, "1000").await;
    let wid = wo["id"].as_str().unwrap();
    let mid = c.child(&fl, "manager", wid, "impl-manager", "1000").await["id"]
        .as_str()
        .unwrap()
        .to_owned();
    let leaf = c.child(&fl, "impl-manager", &mid, "build", "50").await["id"]
        .as_str()
        .unwrap()
        .to_owned();
    // return first, then a late Spend Report: over budget but in_review is never paused
    c.ok(
        c.post(
            &format!("/work_items/{leaf}/return"),
            fl.w("build"),
            json!({"result": "r"}),
        )
        .await,
        200,
    )
    .await;
    c.ok(
        c.post(
            "/spend_reports",
            fl.w("build"),
            json!({"work_item_id": leaf, "amount_nano": "60"}),
        )
        .await,
        201,
    )
    .await;
    assert_eq!(c.state(&leaf).await, "in_review");
    c.ok(
        c.post(
            &format!("/work_items/{leaf}/reject"),
            fl.w("impl-manager"),
            json!({"reason": "no"}),
        )
        .await,
        200,
    )
    .await;
    assert_eq!(c.state(&leaf).await, "paused");
    assert_eq!(
        (c.state(&mid).await.as_str(), c.state(wid).await.as_str()),
        ("in_work", "in_work")
    );
    let ev = c.events(wid).await;
    let tail: Vec<&str> = ev.iter().rev().take(2).map(|e| e.0.as_str()).collect();
    assert_eq!(tail, ["paused", "rejected"]);
    let who: (String,) =
        sqlx::query_as("SELECT actor_kind FROM history_events WHERE kind = 'paused'")
            .fetch_one(&c.app.db.pool)
            .await
            .unwrap();
    assert_eq!(who.0, "system");
}

/// S3: the served schema discriminates WorkAny by `kind`.
#[tokio::test]
async fn work_any_is_discriminated_by_kind() {
    let c = Ctx::new().await;
    let doc: Value = c.app.get("/rest/v1/openapi.json").await.json();
    let s = &doc["components"]["schemas"]["WorkAny"];
    assert!(s["oneOf"].is_array(), "{s}");
    assert_eq!(s["discriminator"]["propertyName"], "kind", "{s}");
}

fn sid(v: &Value) -> String {
    v["id"].as_str().unwrap().to_owned()
}

impl Ctx {
    async fn station(&self, id: &str) -> Value {
        self.ok(self.get(&format!("/stations/{id}"), &self.admin).await, 200)
            .await
    }

    async fn push_back(&self, fl: &Floor, supplier: &str, id: &str, reasons: &str) -> Reply {
        self.post(
            &format!("/work_items/{id}/push_back"),
            fl.w(supplier),
            json!({"reasons": reasons}),
        )
        .await
    }

    async fn amend(&self, t: &str, id: &str, body: Value) -> Reply {
        self.post(&format!("/work_items/{id}/amend"), t, body).await
    }

    async fn set_rounds(&self, rev: &str, rounds: Value) -> Reply {
        self.patch(
            &format!("/floor_revisions/{rev}"),
            &self.admin,
            json!({"handoff_rounds": rounds}),
        )
        .await
    }

    async fn states_of(&self, kind: &str, id: &str) -> Vec<(String, String)> {
        sqlx::query_as(
            "SELECT from_state, to_state FROM history_events WHERE kind = $1 AND work_item_id = $2 ORDER BY seq",
        )
        .bind(kind)
        .bind(id.parse::<Uuid>().unwrap())
        .fetch_all(&self.app.db.pool)
        .await
        .unwrap()
    }
}

#[tokio::test]
async fn push_back_rounds_until_they_are_used_up() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    c.ok(c.set_rounds(&fl.rev, json!(2)).await, 200).await;
    let wo = sid(&c.submit_only(&fl, "100").await);
    let next = sid(&c.submit_only(&fl, "100").await);
    for round in 1..=2 {
        let r = c
            .ok(
                c.push_back(&fl, "manager", &wo, &format!("unclear {round}"))
                    .await,
                200,
            )
            .await;
        assert_eq!(
            (
                r["state"].as_str(),
                r["push_back_round"].as_i64(),
                r["handoff_rounds"].as_i64()
            ),
            (Some("pushed_back"), Some(round), Some(2))
        );
        assert_eq!(
            r["current_station_id"],
            Value::Null,
            "a Work Order pushed back is at its User customer"
        );
        assert_eq!(
            c.state(&next).await,
            "in_handoff",
            "nothing waits behind an item that is pushed back"
        );
        assert_eq!(c.station(fl.s("manager")).await["handoff_load"], 2);
        problem(
            &c.post(
                &format!("/work_items/{wo}/commit"),
                fl.w("manager"),
                json!({"understanding": "u"}),
            )
            .await,
            409,
            "invalid_state",
        );
        problem(
            &c.push_back(&fl, "manager", &wo, "again").await,
            409,
            "invalid_state",
        );
        let r = c
            .ok(
                c.amend(&c.member, &wo, json!({"reply": format!("reply {round}")}))
                    .await,
                200,
            )
            .await;
        assert_eq!(
            (r["state"].as_str(), r["push_back_round"].as_i64()),
            (Some("in_handoff"), Some(round))
        );
    }
    let d = c.detail(&wo, "pushed_back").await;
    assert_eq!(
        d[1],
        json!({"reasons": "unclear 2", "round": 2, "rounds": 2})
    );
    let am = c.detail(&wo, "amended").await;
    assert_eq!(
        am[0],
        json!({"reply": "reply 1", "changes": {}, "rounds_reset": false})
    );
    assert_eq!(
        c.states_of("amended", &wo).await[0],
        ("pushed_back".to_owned(), "in_handoff".to_owned())
    );
    let r = c.push_back(&fl, "manager", &wo, "still unclear").await;
    problem(&r, 409, "invalid_state");
    assert!(
        r.json()["detail"].as_str().unwrap().contains("commit"),
        "{}",
        r.json()
    );
    c.commit(&fl, "manager", &wo).await;
    assert_eq!(c.state(&next).await, "in_handoff");
    assert_eq!(
        c.kinds(&wo).await,
        [
            "submitted",
            "pushed_back",
            "amended",
            "pushed_back",
            "amended",
            "committed"
        ]
    );
}

#[tokio::test]
async fn with_no_handoff_rounds_push_back_is_refused() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    c.ok(c.set_rounds(&fl.rev, json!(0)).await, 200).await;
    let wo = c.submit_only(&fl, "100").await;
    assert_eq!(wo["handoff_rounds"], 0);
    problem(
        &c.push_back(&fl, "manager", &sid(&wo), "why").await,
        409,
        "invalid_state",
    );
    assert_eq!(c.state(&sid(&wo)).await, "in_handoff");
    assert_eq!(
        c.commit(&fl, "manager", &sid(&wo)).await["state"],
        "in_work"
    );
}

#[tokio::test]
async fn a_child_pushed_back_is_at_its_customer_station() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let wo = sid(&c.submit(&fl, "100").await);
    let ch = sid(&c
        .child_only(&fl, "manager", &wo, "impl-manager", "10")
        .await);
    assert_eq!(
        c.item(&ch).await["current_station_id"],
        fl.s("impl-manager")
    );
    let r = c
        .ok(
            c.push_back(&fl, "impl-manager", &ch, "which API?").await,
            200,
        )
        .await;
    assert_eq!(r["current_station_id"], fl.s("manager"));
    let at_manager = c
        .all(
            &format!("/work_items?current_station_id={}", fl.s("manager")),
            &c.admin,
            10,
        )
        .await;
    assert!(at_manager.iter().any(|i| i["id"] == ch.as_str()));
    let row: (Uuid,) =
        sqlx::query_as("SELECT target_station_id FROM history_events WHERE kind = 'pushed_back'")
            .fetch_one(&c.app.db.pool)
            .await
            .unwrap();
    assert_eq!(row.0.to_string(), fl.s("manager"));
    let r = c
        .ok(
            c.amend(fl.w("manager"), &ch, json!({"reply": "the REST one"}))
                .await,
            200,
        )
        .await;
    assert_eq!(r["current_station_id"], fl.s("impl-manager"));
}

#[tokio::test]
async fn children_may_be_created_while_the_parent_is_in_handoff_or_pushed_back() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let wo = sid(&c.submit_only(&fl, "100").await);
    let a = c.child_only(&fl, "manager", &wo, "plan-manager", "5").await;
    assert_eq!(a["state"], "in_handoff");
    c.ok(c.push_back(&fl, "manager", &wo, "scope?").await, 200)
        .await;
    let b = c.child_only(&fl, "manager", &wo, "plan-manager", "5").await;
    assert_eq!(b["state"], "in_handoff");
    c.ok(
        c.amend(&c.member, &wo, json!({"reply": "all of it"})).await,
        200,
    )
    .await;
    c.commit(&fl, "manager", &wo).await;
    c.child(&fl, "manager", &wo, "plan-manager", "5").await;
    let other = sid(&c.submit(&fl, "100").await);
    c.ok(
        c.post(
            &format!("/work_items/{other}/return"),
            fl.w("manager"),
            json!({"result": "r"}),
        )
        .await,
        200,
    )
    .await;
    problem(
        &c.post(
            "/work_items",
            fl.w("manager"),
            json!({"parent_id": other, "supplying_station_id": fl.s("plan-manager"), "title": "t", "request": "r", "budget_nano": "5"}),
        )
        .await,
        409,
        "invalid_state",
    );
    assert_eq!(c.item(&wo).await["children_count"], 3);
}

#[tokio::test]
async fn amend_after_commit_goes_back_to_handoff_with_fresh_rounds() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let wo = sid(&c.submit(&fl, "1000").await);
    let x = sid(&c
        .child_only(&fl, "manager", &wo, "impl-manager", "10")
        .await);
    c.ok(c.push_back(&fl, "impl-manager", &x, "what for?").await, 200)
        .await;
    c.ok(
        c.amend(fl.w("manager"), &x, json!({"reply": "for B"}))
            .await,
        200,
    )
    .await;
    assert_eq!(c.commit(&fl, "impl-manager", &x).await["state"], "in_work");
    let y = sid(&c.child(&fl, "manager", &wo, "impl-manager", "10").await);
    let z = sid(&c.child(&fl, "manager", &wo, "impl-manager", "10").await);
    assert_eq!(
        (c.state(&y).await.as_str(), c.state(&z).await.as_str()),
        ("in_work", "in_work"),
        "every committed item is in work at once"
    );
    let r = c
        .ok(
            c.amend(
                fl.w("manager"),
                &x,
                json!({"reply": "the request changed", "request": "new request", "title": "C"}),
            )
            .await,
            200,
        )
        .await;
    assert_eq!(
        (
            r["state"].as_str(),
            r["push_back_round"].as_i64(),
            r["request"].as_str()
        ),
        (Some("in_handoff"), Some(0), Some("new request"))
    );
    assert_eq!(r["commitment"], Value::Null);
    let d = c.detail(&wo, "amended").await;
    assert_eq!(
        d[1],
        json!({"reply": "the request changed", "changes": {"request": {"old": "r", "new": "new request"}}, "rounds_reset": true})
    );
    assert_eq!(
        c.states_of("amended", &x).await[1],
        ("in_work".to_owned(), "in_handoff".to_owned())
    );
    let st = c.station(fl.s("impl-manager")).await;
    assert_eq!(
        (st["load"].as_i64(), st["handoff_load"].as_i64()),
        (Some(2), Some(1))
    );
    assert!(
        !c.kinds(&wo).await.contains(&"started".to_owned()),
        "nothing queues, so nothing is started later"
    );
    c.ok(c.push_back(&fl, "impl-manager", &x, "and now?").await, 200)
        .await;
}

#[tokio::test]
async fn amend_of_a_paused_item_goes_back_to_handoff() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let wo = sid(&c.submit(&fl, "1000").await);
    let x = sid(&c.child(&fl, "manager", &wo, "impl-manager", "10").await);
    c.ok(
        c.post(
            "/spend_reports",
            fl.w("impl-manager"),
            json!({"work_item_id": x, "amount_nano": "10"}),
        )
        .await,
        201,
    )
    .await;
    assert_eq!(c.state(&x).await, "paused");
    let r = c
        .ok(
            c.amend(fl.w("manager"), &x, json!({"reply": "rethink"}))
                .await,
            200,
        )
        .await;
    assert_eq!(r["state"], "in_handoff");
    assert_eq!(
        c.states_of("amended", &x).await,
        [("paused".to_owned(), "in_handoff".to_owned())]
    );
    assert_eq!(c.station(fl.s("impl-manager")).await["load"], 0);
}

#[tokio::test]
async fn handoff_refusals() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let wo = sid(&c.submit(&fl, "100").await);
    let ch = sid(&c
        .child_only(&fl, "manager", &wo, "impl-manager", "10")
        .await);
    let commit = |t: &str, body: Value| {
        let (c, t, ch) = (&c, t.to_owned(), ch.clone());
        async move { c.post(&format!("/work_items/{ch}/commit"), &t, body).await }
    };
    let push = |t: &str, body: Value| {
        let (c, t, ch) = (&c, t.to_owned(), ch.clone());
        async move {
            c.post(&format!("/work_items/{ch}/push_back"), &t, body)
                .await
        }
    };
    let u = json!({"understanding": "u"});
    let rs = json!({"reasons": "r"});
    for (t, status, code) in [
        (fl.w("manager"), 403, "forbidden"),
        (c.member.as_str(), 403, "forbidden"),
        (fl.w("plan-manager"), 404, "not_found"),
    ] {
        problem(&commit(t, u.clone()).await, status, code);
        problem(&push(t, rs.clone()).await, status, code);
    }
    for b in [json!({"understanding": ""}), json!({})] {
        let r = commit(fl.w("impl-manager"), b).await;
        assert_eq!(r.status, 422);
        assert_eq!(r.json()["errors"][0]["pointer"], "/understanding");
    }
    for b in [json!({"reasons": ""}), json!({})] {
        let r = push(fl.w("impl-manager"), b).await;
        assert_eq!(r.status, 422);
        assert_eq!(r.json()["errors"][0]["pointer"], "/reasons");
    }
    let mut long = u.clone();
    long["understanding"] = json!("u".repeat(100_001));
    assert_eq!(commit(fl.w("impl-manager"), long).await.status, 422);
    problem(
        &c.amend(fl.w("manager"), &ch, json!({"reply": "x"})).await,
        409,
        "invalid_state",
    );
    c.ok(push(fl.w("impl-manager"), rs.clone()).await, 200)
        .await;
    for (t, status, code) in [
        (fl.w("impl-manager"), 403, "forbidden"),
        (c.member.as_str(), 403, "forbidden"),
        (fl.w("plan-manager"), 404, "not_found"),
    ] {
        problem(&c.amend(t, &ch, json!({"reply": "x"})).await, status, code);
    }
    for (b, pointer) in [
        (json!({"reply": ""}), "/reply"),
        (json!({}), "/reply"),
        (json!({"reply": "x", "title": ""}), "/title"),
        (json!({"reply": "x", "request": ""}), "/request"),
        (json!({"reply": "x", "title": "t".repeat(1001)}), "/title"),
    ] {
        let r = c.amend(fl.w("manager"), &ch, b.clone()).await;
        assert_eq!(r.status, 422, "{b}");
        assert_eq!(r.json()["errors"][0]["pointer"], pointer, "{b}");
    }
    assert_eq!(
        c.amend(fl.w("manager"), &ch, json!({"reply": "x", "other": 1}))
            .await
            .status,
        422
    );
    assert_eq!(c.state(&ch).await, "pushed_back");
    c.ok(
        c.amend(fl.w("manager"), &ch, json!({"reply": "x"})).await,
        200,
    )
    .await;
    c.commit(&fl, "impl-manager", &ch).await;
    problem(
        &commit(fl.w("impl-manager"), u.clone()).await,
        409,
        "invalid_state",
    );
    problem(
        &push(fl.w("impl-manager"), rs.clone()).await,
        409,
        "invalid_state",
    );
    c.ok(
        c.post(
            &format!("/work_items/{ch}/return"),
            fl.w("impl-manager"),
            json!({"result": "r"}),
        )
        .await,
        200,
    )
    .await;
    problem(
        &c.amend(fl.w("manager"), &ch, json!({"reply": "x"})).await,
        409,
        "invalid_state",
    );
    c.ok(
        c.post(
            &format!("/work_items/{ch}/accept"),
            fl.w("manager"),
            json!({}),
        )
        .await,
        200,
    )
    .await;
    problem(
        &c.amend(fl.w("manager"), &ch, json!({"reply": "x"})).await,
        409,
        "invalid_state",
    );
    let unknown = Uuid::now_v7();
    problem(
        &c.post(
            &format!("/work_items/{unknown}/commit"),
            fl.w("impl-manager"),
            u,
        )
        .await,
        404,
        "not_found",
    );
}

#[tokio::test]
async fn who_may_amend_a_work_order() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let wo = sid(&c.submit_only(&fl, "100").await);
    c.ok(c.push_back(&fl, "manager", &wo, "why?").await, 200)
        .await;
    let viewer = c.user("viewer", &ALL).await;
    let no_work = c.user("member", &[Scope::Read]).await;
    for (t, status, code) in [
        (viewer.as_str(), 403, "forbidden"),
        (no_work.as_str(), 403, "forbidden"),
        (fl.w("manager"), 403, "forbidden"),
        (fl.w("impl-manager"), 404, "not_found"),
    ] {
        problem(&c.amend(t, &wo, json!({"reply": "x"})).await, status, code);
    }
    let sa = insert_service_account(&c.app.db, None, Some("member"), "active", c.owner).await;
    let t = mint_token(
        &c.app.db,
        &c.app.state.keys,
        Holder::ServiceAccount(sa),
        &RW,
        None,
    )
    .await
    .secret;
    c.ok(c.amend(&t, &wo, json!({"reply": "because"})).await, 200)
        .await;
    let actor: (String, Uuid) = sqlx::query_as(
        "SELECT actor_kind, actor_service_account_id FROM history_events WHERE kind = 'amended'",
    )
    .fetch_one(&c.app.db.pool)
    .await
    .unwrap();
    assert_eq!(actor, ("service_account".to_owned(), sa));
    c.ok(c.push_back(&fl, "manager", &wo, "and?").await, 200)
        .await;
    c.ok(
        c.amend(&c.admin, &wo, json!({"reply": "and so"})).await,
        200,
    )
    .await;
}

#[tokio::test]
async fn handoff_rounds_are_set_on_unfrozen_revisions_and_forks_copy_them() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let rev = c
        .ok(
            c.get(&format!("/floor_revisions/{}", fl.rev), &c.admin)
                .await,
            200,
        )
        .await;
    assert_eq!(rev["handoff_rounds"], 5);
    let r = c.ok(c.set_rounds(&fl.rev, json!(3)).await, 200).await;
    assert_eq!(r["handoff_rounds"], 3);
    assert!(r["stations"].is_array(), "the Revision with its tree");
    for bad in [
        json!(-1),
        json!(null),
        json!("3"),
        json!(1.5),
        json!(2_147_483_648_i64),
    ] {
        let r = c.set_rounds(&fl.rev, bad.clone()).await;
        assert_eq!(r.status, 422, "{bad}");
    }
    let path = format!("/floor_revisions/{}", fl.rev);
    assert_eq!(c.patch(&path, &c.admin, json!({})).await.status, 422);
    assert_eq!(
        c.patch(&path, &c.admin, json!({"handoff_rounds": 1, "x": 1}))
            .await
            .status,
        422
    );
    let viewer = c.user("viewer", &ALL).await;
    problem(
        &c.patch(&path, &viewer, json!({"handoff_rounds": 1})).await,
        403,
        "forbidden",
    );
    problem(
        &c.patch(
            &format!("/floor_revisions/{}", Uuid::now_v7()),
            &c.admin,
            json!({"handoff_rounds": 1}),
        )
        .await,
        404,
        "not_found",
    );
    let wo = c.submit_only(&fl, "100").await;
    assert_eq!(wo["handoff_rounds"], 3);
    problem(
        &c.set_rounds(&fl.rev, json!(4)).await,
        409,
        "revision_frozen",
    );
    let fork = c
        .made(
            "/floor_revisions",
            &c.admin,
            json!({"from_revision_id": fl.rev}),
        )
        .await;
    assert_eq!(fork["handoff_rounds"], 3, "a fork copies it");
    let r = c
        .ok(
            c.set_rounds(fork["id"].as_str().unwrap(), json!(0)).await,
            200,
        )
        .await;
    assert_eq!(r["handoff_rounds"], 0);
    let still = c.ok(c.get(&path, &c.admin).await, 200).await;
    assert_eq!(still["handoff_rounds"], 3);
}

#[tokio::test]
async fn load_on_start_is_set_on_unfrozen_revisions_is_not_checked_against_skills_and_forks_copy_it()
 {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let path = format!("/floor_revisions/{}", fl.rev);
    let rev = c.ok(c.get(&path, &c.admin).await, 200).await;
    assert_eq!(rev["load_on_start"], json!([]));
    // Neither name is a Skill of the Revision: `loop` is a harness built-in, and Matara does not tell them apart.
    let r = c
        .ok(
            c.patch(
                &path,
                &c.admin,
                json!({"load_on_start": ["floor-services", "loop"]}),
            )
            .await,
            200,
        )
        .await;
    assert_eq!(r["load_on_start"], json!(["floor-services", "loop"]));
    assert_eq!(r["handoff_rounds"], 5, "the other setting is kept");
    let r = c
        .ok(
            c.patch(&path, &c.admin, json!({"handoff_rounds": 2})).await,
            200,
        )
        .await;
    assert_eq!(r["load_on_start"], json!(["floor-services", "loop"]));
    let bad = c
        .patch(
            &path,
            &c.admin,
            json!({"load_on_start": ["loop", "Not A Key", "loop"], "handoff_rounds": -1}),
        )
        .await;
    problem(&bad, 422, "invalid_field");
    let pointers: Vec<String> = bad.json()["errors"]
        .as_array()
        .unwrap()
        .iter()
        .map(|e| e["pointer"].as_str().unwrap().to_owned())
        .collect();
    assert_eq!(
        pointers,
        ["/handoff_rounds", "/load_on_start/1", "/load_on_start/2"]
    );
    problem(
        &c.patch(&path, &c.admin, json!({"load_on_start": null}))
            .await,
        422,
        "invalid_field",
    );
    let r = c
        .ok(
            c.patch(&path, &c.admin, json!({"load_on_start": ["loop"]}))
                .await,
            200,
        )
        .await;
    assert_eq!(
        r["load_on_start"],
        json!(["loop"]),
        "a PATCH replaces the list"
    );
    c.submit_only(&fl, "100").await;
    problem(
        &c.patch(&path, &c.admin, json!({"load_on_start": []})).await,
        409,
        "revision_frozen",
    );
    let fork = c
        .made(
            "/floor_revisions",
            &c.admin,
            json!({"from_revision_id": fl.rev}),
        )
        .await;
    assert_eq!(fork["load_on_start"], json!(["loop"]), "a fork copies it");
    let fork_path = format!("/floor_revisions/{}", fork["id"].as_str().unwrap());
    let r = c
        .ok(
            c.patch(&fork_path, &c.admin, json!({"load_on_start": []}))
                .await,
            200,
        )
        .await;
    assert_eq!(r["load_on_start"], json!([]));
    let still = c.ok(c.get(&path, &c.admin).await, 200).await;
    assert_eq!(still["load_on_start"], json!(["loop"]));
}

#[tokio::test]
async fn runtime_is_an_opaque_object_set_on_unfrozen_revisions_and_forks_copy_it() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let path = format!("/floor_revisions/{}", fl.rev);
    let rev = c.ok(c.get(&path, &c.admin).await, 200).await;
    assert_eq!(rev["runtime"], json!({}));
    // Matara reads nothing inside: any keys and any values.
    let body = json!({"docker": {"image": "ghcr.io/x/runner:1"}, "other": [1, null, "z"]});
    let r = c
        .ok(
            c.patch(&path, &c.admin, json!({"runtime": body})).await,
            200,
        )
        .await;
    assert_eq!(r["runtime"], body);
    assert_eq!(r["handoff_rounds"], 5, "the other settings are kept");
    let r = c
        .ok(
            c.patch(&path, &c.admin, json!({"handoff_rounds": 2})).await,
            200,
        )
        .await;
    assert_eq!(r["runtime"], body, "a PATCH without it keeps it");
    for bad in [json!([]), json!("x"), json!(3), json!(null)] {
        problem(
            &c.patch(&path, &c.admin, json!({"runtime": bad})).await,
            422,
            "invalid_field",
        );
    }
    let big = c
        .patch(
            &path,
            &c.admin,
            json!({"runtime": {"x": "y".repeat(65_536)}}),
        )
        .await;
    problem(&big, 422, "invalid_field");
    assert_eq!(big.json()["errors"][0]["pointer"], "/runtime");
    let still = c.ok(c.get(&path, &c.admin).await, 200).await;
    assert_eq!(still["runtime"], body);
    let r = c
        .ok(c.patch(&path, &c.admin, json!({"runtime": {}})).await, 200)
        .await;
    assert_eq!(r["runtime"], json!({}), "a PATCH replaces the object");
    c.ok(
        c.patch(&path, &c.admin, json!({"runtime": body})).await,
        200,
    )
    .await;
    c.submit_only(&fl, "100").await;
    problem(
        &c.patch(&path, &c.admin, json!({"runtime": {}})).await,
        409,
        "revision_frozen",
    );
    let fork = c
        .made(
            "/floor_revisions",
            &c.admin,
            json!({"from_revision_id": fl.rev}),
        )
        .await;
    assert_eq!(fork["runtime"], body, "a fork copies it");
    let fork_path = format!("/floor_revisions/{}", fork["id"].as_str().unwrap());
    let r = c
        .ok(
            c.patch(&fork_path, &c.admin, json!({"runtime": {"docker": {}}}))
                .await,
            200,
        )
        .await;
    assert_eq!(r["runtime"], json!({"docker": {}}));
    let still = c.ok(c.get(&path, &c.admin).await, 200).await;
    assert_eq!(still["runtime"], body);
}

#[tokio::test]
async fn handoff_writes_are_idempotent() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let wo = sid(&c.submit_only(&fl, "100").await);
    let once = |path: String, t: String, body: Value, key: &'static str| {
        let c = &c;
        async move {
            let r1 = c
                .call_key(Method::POST, &path, &t, Some(body.clone()), key)
                .await;
            let r2 = c.call_key(Method::POST, &path, &t, Some(body), key).await;
            assert_eq!(
                (r1.status.as_u16(), r2.status.as_u16()),
                (200, 200),
                "{}",
                String::from_utf8_lossy(&r1.body)
            );
            assert_eq!(r2.header("idempotent-replayed"), "true");
            assert_eq!(r1.json(), r2.json());
        }
    };
    let m = fl.w("manager").to_owned();
    once(
        format!("/work_items/{wo}/push_back"),
        m.clone(),
        json!({"reasons": "r"}),
        "pb",
    )
    .await;
    assert_eq!(c.item(&wo).await["push_back_round"], 1);
    once(
        format!("/work_items/{wo}/amend"),
        c.member.clone(),
        json!({"reply": "x", "title": "T2"}),
        "am",
    )
    .await;
    once(
        format!("/work_items/{wo}/commit"),
        m.clone(),
        json!({"understanding": "u"}),
        "cm",
    )
    .await;
    let k = c.kinds(&wo).await;
    assert_eq!(k, ["submitted", "pushed_back", "amended", "committed"]);
    problem(
        &c.call_key(
            Method::POST,
            &format!("/work_items/{wo}/commit"),
            &m,
            Some(json!({"understanding": "other"})),
            "cm",
        )
        .await,
        422,
        "idempotency_key_reused",
    );
}

// ---------------------------------------------------------------- Cancel

impl Ctx {
    async fn cancel(&self, t: &str, id: &str, body: Value) -> Reply {
        self.post(&format!("/work_items/{id}/cancel"), t, body)
            .await
    }

    async fn spend(&self, t: &str, id: &str, amount: &str) -> Reply {
        self.post(
            "/spend_reports",
            t,
            json!({"work_item_id": id, "amount_nano": amount}),
        )
        .await
    }

    async fn loads(&self, fl: &Floor, station: &str) -> (i64, i64) {
        let st = self.station(fl.s(station)).await;
        (
            st["load"].as_i64().unwrap(),
            st["handoff_load"].as_i64().unwrap(),
        )
    }
}

#[tokio::test]
async fn cancel_of_a_work_order_cancels_everything_open_below_it() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let wo = sid(&c.submit(&fl, "1000").await);
    let a = sid(&c.child(&fl, "manager", &wo, "impl-manager", "500").await);
    let b = sid(&c.child(&fl, "impl-manager", &a, "build", "50").await);
    c.ok(
        c.post(
            &format!("/work_items/{b}/return"),
            fl.w("build"),
            json!({"result": "done"}),
        )
        .await,
        200,
    )
    .await;
    c.ok(
        c.post(
            &format!("/work_items/{b}/accept"),
            fl.w("impl-manager"),
            json!({}),
        )
        .await,
        200,
    )
    .await;
    let d = sid(&c.child(&fl, "impl-manager", &a, "review", "10").await);
    c.ok(c.spend(fl.w("review"), &d, "10").await, 201).await;
    assert_eq!(c.state(&d).await, "paused");
    let e = sid(&c
        .child_only(&fl, "manager", &wo, "plan-manager", "20")
        .await);
    assert_eq!(c.state(&e).await, "in_handoff");

    let r = c
        .ok(
            c.cancel(&c.member, &wo, json!({"reason": "not needed any more"}))
                .await,
            200,
        )
        .await;
    assert_eq!(
        (r["state"].as_str(), r["kind"].as_str()),
        (Some("cancelled"), Some("work_order"))
    );
    assert_eq!(r["current_station_id"], Value::Null);
    assert_eq!(
        (r["budget_nano"].as_str(), r["spent_nano"].as_str()),
        (Some("1000"), Some("10")),
        "Budget and spend stay as they are"
    );
    for (id, want) in [
        (&wo, "cancelled"),
        (&a, "cancelled"),
        (&b, "accepted"),
        (&d, "cancelled"),
        (&e, "cancelled"),
    ] {
        assert_eq!(c.state(id).await, want);
    }
    let ia = c.item(&a).await;
    assert_eq!(
        (
            ia["children_count"].as_i64(),
            ia["accepted_children_count"].as_i64(),
            ia["cancelled_children_count"].as_i64(),
            ia["current_station_id"].as_str(),
        ),
        (Some(2), Some(1), Some(1), Some(fl.s("manager")))
    );
    let id = c.item(&d).await;
    assert_eq!(
        (id["budget_nano"].as_str(), id["spent_nano"].as_str()),
        (Some("10"), Some("10"))
    );

    // one `cancelled` per item: the item of the call first, then by depth and age
    let hist = c
        .all(
            &format!("/work_orders/{wo}/history?kind=cancelled"),
            &c.admin,
            50,
        )
        .await;
    let got: Vec<(&str, &str, &str, &str)> = hist
        .iter()
        .map(|h| {
            (
                h["work_item_id"].as_str().unwrap(),
                h["from_state"].as_str().unwrap(),
                h["to_state"].as_str().unwrap(),
                h["target_station_id"].as_str().unwrap(),
            )
        })
        .collect();
    assert_eq!(
        got,
        [
            (wo.as_str(), "in_work", "cancelled", fl.s("manager")),
            (a.as_str(), "in_work", "cancelled", fl.s("impl-manager")),
            (e.as_str(), "in_handoff", "cancelled", fl.s("plan-manager")),
            (d.as_str(), "paused", "cancelled", fl.s("review")),
        ]
    );
    for h in &hist {
        assert_eq!(h["actor_kind"], "user");
        assert_eq!(
            h["detail"],
            json!({"reason": "not needed any more", "cancelled_with": wo})
        );
    }
    let listed = c
        .all(
            &format!("/work_items?work_order_id={wo}&state=cancelled"),
            &c.admin,
            50,
        )
        .await;
    assert_eq!(listed.len(), 4);
    for s in ["manager", "impl-manager", "plan-manager", "build", "review"] {
        assert_eq!(c.loads(&fl, s).await, (0, 0), "{s}");
    }

    // final: neither a second cancel nor a cancel of what was accepted
    let r = c.cancel(&c.member, &wo, json!({})).await;
    problem(&r, 409, "invalid_state");
    assert_eq!(r.json()["detail"], "The Work Item is cancelled.");
    let r = c.cancel(fl.w("impl-manager"), &b, json!({})).await;
    problem(&r, 409, "invalid_state");
    assert_eq!(r.json()["detail"], "The Work Item is accepted.");
    assert_eq!(
        c.kinds(&wo)
            .await
            .iter()
            .filter(|k| *k == "cancelled")
            .count(),
        4
    );
}

#[tokio::test]
async fn a_station_cancels_its_child_and_a_cancelled_item_refuses_further_work() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let wo = sid(&c.submit(&fl, "1000").await);
    let x = sid(&c.child(&fl, "manager", &wo, "impl-manager", "100").await);
    let y = sid(&c.child(&fl, "impl-manager", &x, "build", "10").await);
    let (m, im, bd) = (fl.w("manager"), fl.w("impl-manager"), fl.w("build"));
    let q = c
        .made(
            &format!("/work_items/{x}/questions"),
            im,
            json!({"text": "Which repo?", "wait": true}),
        )
        .await;

    // the body may be absent
    let r = c
        .call(Method::POST, &format!("/work_items/{x}/cancel"), m, None)
        .await;
    let r = c.ok(r, 200).await;
    assert_eq!(
        (r["state"].as_str(), r["current_station_id"].as_str()),
        (Some("cancelled"), Some(fl.s("manager")))
    );
    assert_eq!(c.state(&y).await, "cancelled");
    assert_eq!(c.state(&wo).await, "in_work", "the parent goes on");
    assert_eq!(
        c.item(&wo).await["cancelled_children_count"].as_i64(),
        Some(1)
    );
    let d = c.detail(&wo, "cancelled").await;
    assert_eq!(
        d,
        [
            json!({"reason": null, "cancelled_with": x}),
            json!({"reason": null, "cancelled_with": x})
        ]
    );
    let (actor_kind, station): (String, Option<Uuid>) = sqlx::query_as(
        "SELECT actor_kind, actor_station_id FROM history_events WHERE kind = 'cancelled' AND work_item_id = $1",
    )
    .bind(y.parse::<Uuid>().unwrap())
    .fetch_one(&c.app.db.pool)
    .await
    .unwrap();
    assert_eq!(
        (actor_kind.as_str(), station.map(|s| s.to_string())),
        ("service_account", Some(fl.s("manager").to_owned()))
    );

    // its open Question closed
    let qr = c
        .ok(
            c.get(&format!("/questions/{}", sid(&q)), &c.admin).await,
            200,
        )
        .await;
    assert_eq!(qr["state"], "closed");
    assert_eq!(
        c.detail(&wo, "question_closed").await,
        [json!({"question_id": sid(&q), "reason": "cancelled"})]
    );
    let k = c.kinds(&wo).await;
    assert_eq!(
        k[k.len() - 3..],
        ["cancelled", "cancelled", "question_closed"]
    );

    // nothing moves a cancelled item
    let post = |path: String, t: &'static str, body: Value| {
        let c = &c;
        async move { c.post(&path, t, body).await }
    };
    let (m, im, bd): (&'static str, &'static str, &'static str) = (
        Box::leak(m.to_owned().into_boxed_str()),
        Box::leak(im.to_owned().into_boxed_str()),
        Box::leak(bd.to_owned().into_boxed_str()),
    );
    let refused = [
        (
            format!("/work_items/{x}/commit"),
            im,
            json!({"understanding": "u"}),
        ),
        (
            format!("/work_items/{x}/push_back"),
            im,
            json!({"reasons": "r"}),
        ),
        (format!("/work_items/{x}/amend"), m, json!({"reply": "r"})),
        (
            format!("/work_items/{x}/return"),
            im,
            json!({"result": "r"}),
        ),
        (format!("/work_items/{x}/accept"), m, json!({})),
        (format!("/work_items/{x}/reject"), m, json!({"reason": "r"})),
        (format!("/work_items/{x}/cancel"), m, json!({})),
        (
            format!("/work_items/{x}/budget_changes"),
            m,
            json!({"delta_nano": "5"}),
        ),
        (
            format!("/work_items/{x}/questions"),
            im,
            json!({"text": "t"}),
        ),
        (
            format!("/work_items/{x}/repositories"),
            im,
            json!({"name": "repo"}),
        ),
        (
            format!("/work_items/{y}/return"),
            bd,
            json!({"result": "r"}),
        ),
        (
            "/work_items".to_owned(),
            im,
            json!({"parent_id": x, "supplying_station_id": fl.s("build"), "title": "C", "request": "r", "budget_nano": "1"}),
        ),
    ];
    for (path, t, body) in refused {
        let r = post(path.clone(), t, body).await;
        problem(&r, 409, "invalid_state");
        assert!(
            !path.ends_with("/budget_changes")
                || r.json()["detail"] == "The Work Item is cancelled.",
            "{path}"
        );
    }
    // but what its Station used before it stopped is still reported, and charged up the tree
    c.ok(c.spend(bd, &y, "7").await, 201).await;
    assert_eq!(
        (
            c.item(&y).await["spent_nano"].as_str(),
            c.item(&x).await["spent_nano"].as_str(),
            c.item(&wo).await["spent_nano"].as_str(),
            c.state(&y).await.as_str(),
        ),
        (Some("7"), Some("7"), Some("7"), "cancelled")
    );
}

#[tokio::test]
async fn who_may_cancel() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let wo = sid(&c.submit(&fl, "1000").await);
    let x = sid(&c.child(&fl, "manager", &wo, "impl-manager", "100").await);
    let viewer = c.user("viewer", &ALL).await;
    let reader = c.user("member", &[Scope::Read]).await;

    // a Work Order: a member or higher with `work`; never a Station
    for t in [viewer.as_str(), reader.as_str(), fl.w("manager")] {
        problem(&c.cancel(t, &wo, json!({})).await, 403, "forbidden");
    }
    // a child: its customer Station only
    for t in [c.member.as_str(), c.admin.as_str(), fl.w("impl-manager")] {
        problem(&c.cancel(t, &x, json!({})).await, 403, "forbidden");
    }
    problem(
        &c.cancel(fl.w("plan-manager"), &x, json!({})).await,
        404,
        "not_found",
    );
    problem(
        &c.cancel(&c.member, &Uuid::now_v7().to_string(), json!({}))
            .await,
        404,
        "not_found",
    );
    let r = c.cancel(fl.w("manager"), &x, json!({"why": "x"})).await;
    assert!(
        r.status.is_client_error() && r.status != 409,
        "{}",
        r.status
    );
    let r = c
        .cancel(fl.w("manager"), &x, json!({"reason": "x".repeat(100_001)}))
        .await;
    problem(&r, 422, "invalid_field");
    assert_eq!(r.json()["errors"][0]["pointer"], "/reason");
    assert_eq!(c.state(&x).await, "in_work");
    assert!(!c.kinds(&wo).await.contains(&"cancelled".to_owned()));

    c.ok(
        c.cancel(fl.w("manager"), &x, json!({"reason": ""})).await,
        200,
    )
    .await;
    assert_eq!(
        c.detail(&wo, "cancelled").await,
        [json!({"reason": null, "cancelled_with": x})]
    );
    let admin_order = sid(&c.submit(&fl, "5").await);
    assert_eq!(
        c.ok(c.cancel(&c.admin, &admin_order, json!({})).await, 200)
            .await["state"],
        "cancelled"
    );
}

#[tokio::test]
async fn cancel_is_idempotent() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let wo = sid(&c.submit(&fl, "100").await);
    let path = format!("/work_items/{wo}/cancel");
    let body = json!({"reason": "stop"});
    let r1 = c
        .call_key(Method::POST, &path, &c.member, Some(body.clone()), "cx")
        .await;
    let r2 = c
        .call_key(Method::POST, &path, &c.member, Some(body), "cx")
        .await;
    assert_eq!((r1.status.as_u16(), r2.status.as_u16()), (200, 200));
    assert_eq!(r2.header("idempotent-replayed"), "true");
    assert_eq!(r1.json(), r2.json());
    assert_eq!(c.kinds(&wo).await, ["submitted", "committed", "cancelled"]);
    problem(
        &c.call_key(
            Method::POST,
            &path,
            &c.member,
            Some(json!({"reason": "other"})),
            "cx",
        )
        .await,
        422,
        "idempotency_key_reused",
    );
}

/// Children created while their Work Order is cancelled are cancelled with it or refused: none is left open.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn concurrent_cancel_and_create_leave_nothing_open() {
    let c = Ctx::new().await;
    for _round in 0..4 {
        let fl = Arc::new(c.floor().await);
        let wo = sid(&c.submit(&fl, "100000").await);
        let mid = sid(&c.child(&fl, "manager", &wo, "impl-manager", "10000").await);
        let mut tasks = Vec::new();
        for i in 0..8 {
            let (c, fl, wo, mid) = (c.clone(), fl.clone(), wo.clone(), mid.clone());
            tasks.push(tokio::spawn(async move {
                let (by, parent, to) = match i % 4 {
                    0 => ("manager", &wo, "impl-manager"),
                    1 => ("manager", &wo, "plan-manager"),
                    2 => ("impl-manager", &mid, "build"),
                    _ => ("impl-manager", &mid, "review"),
                };
                let r = c
                    .post(
                        "/work_items",
                        fl.w(by),
                        json!({"parent_id": parent, "supplying_station_id": fl.s(to), "title": "C", "request": "r", "budget_nano": "1"}),
                    )
                    .await;
                assert!(
                    matches!(r.status.as_u16(), 201 | 409),
                    "{}",
                    String::from_utf8_lossy(&r.body)
                );
            }));
        }
        let cancel = {
            let (c, wo) = (c.clone(), wo.clone());
            tokio::spawn(async move {
                let r = c.cancel(&c.member, &wo, json!({})).await;
                assert_eq!(r.status, 200, "{}", String::from_utf8_lossy(&r.body));
            })
        };
        for t in tasks {
            t.await.unwrap();
        }
        cancel.await.unwrap();
        let open: i64 = sqlx::query_scalar(
            "SELECT count(*) FROM work_items WHERE work_order_id = $1 AND state <> 'cancelled'",
        )
        .bind(wo.parse::<Uuid>().unwrap())
        .fetch_one(&c.app.db.pool)
        .await
        .unwrap();
        assert_eq!(open, 0);
        for s in ["manager", "impl-manager", "plan-manager", "build", "review"] {
            assert_eq!(c.loads(&fl, s).await, (0, 0), "{s}");
        }
    }
}

// ---------------------------------------------------------------- No limits

/// Matara holds no Work Limit and no Handoff Limit: nothing queues, whatever a Station already has.
#[tokio::test]
async fn nothing_queues_every_item_is_in_handoff_and_then_in_work_at_once() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let mut orders = Vec::new();
    for _ in 0..3 {
        let wo = c.submit_only(&fl, "1000").await;
        assert_eq!(wo["state"], "in_handoff");
        orders.push(sid(&wo));
    }
    assert_eq!(c.loads(&fl, "manager").await, (0, 3));
    for wo in &orders {
        assert_eq!(c.commit(&fl, "manager", wo).await["state"], "in_work");
    }
    assert_eq!(c.loads(&fl, "manager").await, (3, 0));
    let mut children = Vec::new();
    for wo in &orders {
        for _ in 0..2 {
            let ch = c.child_only(&fl, "manager", wo, "impl-manager", "10").await;
            assert_eq!(ch["state"], "in_handoff");
            children.push(sid(&ch));
        }
    }
    assert_eq!(c.loads(&fl, "impl-manager").await, (0, 6));
    for ch in &children {
        assert_eq!(c.commit(&fl, "impl-manager", ch).await["state"], "in_work");
    }
    assert_eq!(c.loads(&fl, "impl-manager").await, (6, 0));

    // a return, a reject and a cancel start nothing else: there is nothing to start
    c.ok(
        c.post(
            &format!("/work_items/{}/return", children[0]),
            fl.w("impl-manager"),
            json!({"result": "r"}),
        )
        .await,
        200,
    )
    .await;
    c.ok(
        c.post(
            &format!("/work_items/{}/reject", children[0]),
            fl.w("manager"),
            json!({"reason": "no"}),
        )
        .await,
        200,
    )
    .await;
    c.ok(
        c.cancel(fl.w("manager"), &children[1], json!({})).await,
        200,
    )
    .await;
    assert_eq!(c.loads(&fl, "impl-manager").await, (5, 0));
    for wo in &orders {
        let kinds = c.kinds(wo).await;
        assert!(
            !kinds
                .iter()
                .any(|k| k == "started" || k == "handoff_started"),
            "{kinds:?}"
        );
        for kind in ["submitted", "created", "committed"] {
            for d in c.detail(wo, kind).await {
                assert!(d.get("queued_reason").is_none(), "{kind}: {d}");
            }
        }
    }
    // the Station says how much it has, and has no limit to say
    let st = c.station(fl.s("impl-manager")).await;
    assert!(st.get("work_limit").is_none() && st.get("handoff_limit").is_none());
    for state in ["queued_for_work", "queued_for_handoff"] {
        assert_eq!(
            c.get(&format!("/work_items?state={state}"), &c.admin)
                .await
                .status,
            422
        );
    }
}

/// A return and a cancel of the same item: the cancel always lands, before the return or after it.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn concurrent_cancel_and_return_end_cancelled() {
    let c = Ctx::new().await;
    let fl = Arc::new(c.floor().await);
    let wo = sid(&c.submit(&fl, "100000").await);
    let mid = sid(&c.child(&fl, "manager", &wo, "impl-manager", "10000").await);
    for _ in 0..8 {
        let id = sid(&c.child(&fl, "impl-manager", &mid, "build", "5").await);
        let ret = {
            let (c, fl, id) = (c.clone(), fl.clone(), id.clone());
            tokio::spawn(async move {
                c.post(
                    &format!("/work_items/{id}/return"),
                    fl.w("build"),
                    json!({"result": "r"}),
                )
                .await
                .status
                .as_u16()
            })
        };
        let can = {
            let (c, fl, id) = (c.clone(), fl.clone(), id.clone());
            tokio::spawn(async move {
                c.cancel(fl.w("impl-manager"), &id, json!({}))
                    .await
                    .status
                    .as_u16()
            })
        };
        let (ret, can) = (ret.await.unwrap(), can.await.unwrap());
        assert!(matches!((ret, can), (200, 200) | (409, 200)), "{ret} {can}");
        assert_eq!(c.state(&id).await, "cancelled");
    }
    assert_eq!(c.loads(&fl, "build").await, (0, 0));
}
