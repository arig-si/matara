//! Infrastructure identities (ADR-0024): Floor grants, the runs list of a Floor, `actual` reported by the account
//! that runs the Floor, and Station Worker tokens for the account that serves it.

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

// ---------------------------------------------------------------- step 1: Floor grants

#[tokio::test]
async fn an_admin_grants_a_floor_changes_the_purpose_and_takes_it_back() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let sa = c.account("operator").await;
    let path = format!("/service_accounts/{sa}/floor_grants/{}", fl.id);
    problem(&c.get(&path, &c.admin).await, 404, "not_found");

    let g = c.ok(c.grant(&sa, &fl.id, "runs", &c.admin).await, 200);
    assert_eq!(g["kind"], "floor_grant");
    assert_eq!(g["service_account_id"], sa.as_str());
    assert_eq!(g["floor_id"], fl.id.as_str());
    assert_eq!(g["purpose"], "runs");
    assert_eq!(c.ok(c.get(&path, &c.admin).await, 200), g);
    // the same again changes nothing
    assert_eq!(c.ok(c.grant(&sa, &fl.id, "runs", &c.admin).await, 200), g);

    let g2 = c.ok(c.grant(&sa, &fl.id, "serves", &c.admin).await, 200);
    assert_eq!(g2["purpose"], "serves", "one grant per account and Floor");
    assert_eq!(g2["created_at"], g["created_at"]);

    c.ok(c.call(Method::DELETE, &path, &c.admin, None).await, 204);
    problem(&c.get(&path, &c.admin).await, 404, "not_found");
    c.ok(c.call(Method::DELETE, &path, &c.admin, None).await, 204);
}

#[tokio::test]
async fn only_admins_manage_floor_grants() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let sa = c.account("operator").await;
    let path = format!("/service_accounts/{sa}/floor_grants/{}", fl.id);
    // an admin whose token lacks `admin`
    let admin_id = insert_user_with(&c.app.db, "admin", "active").await;
    let narrow = mint_token(
        &c.app.db,
        &c.app.state.keys,
        Holder::User(admin_id),
        &[Scope::Read, Scope::Work, Scope::FloorsWrite],
        None,
    )
    .await
    .secret;
    // an infrastructure identity granted the Floor cannot grant itself, or another account, more
    let runner = c.infra(&fl.id, "runs").await;
    for t in [
        c.member.as_str(),
        c.viewer.as_str(),
        narrow.as_str(),
        fl.w("manager"),
        runner.token.as_str(),
    ] {
        problem(&c.grant(&sa, &fl.id, "runs", t).await, 403, "forbidden");
        problem(
            &c.grant(&runner.id, &fl.id, "serves", t).await,
            403,
            "forbidden",
        );
        problem(
            &c.call(Method::DELETE, &path, t, None).await,
            403,
            "forbidden",
        );
    }
    // reading a grant is for admins, as reading Service Accounts is
    for t in [c.member.as_str(), c.viewer.as_str(), runner.token.as_str()] {
        problem(&c.get(&path, t).await, 403, "forbidden");
    }
    problem(&c.get(&path, &c.admin).await, 404, "not_found");
}

#[tokio::test]
async fn a_floor_is_granted_only_to_an_active_service_account_with_a_role() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let sa = c.account("operator").await;
    let worker_sa = insert_service_account(
        &c.app.db,
        Some(fl.s("manager").parse().unwrap()),
        None,
        "active",
        c.owner,
    )
    .await;
    problem(
        &c.grant(&worker_sa.to_string(), &fl.id, "runs", &c.admin)
            .await,
        409,
        "conflict",
    );
    let off = insert_service_account(&c.app.db, None, Some("viewer"), "deactivated", c.owner).await;
    problem(
        &c.grant(&off.to_string(), &fl.id, "runs", &c.admin).await,
        409,
        "conflict",
    );
    let nobody = Uuid::now_v7().to_string();
    problem(
        &c.grant(&sa, &nobody, "runs", &c.admin).await,
        404,
        "not_found",
    );
    problem(
        &c.grant(&nobody, &fl.id, "runs", &c.admin).await,
        404,
        "not_found",
    );
    let r = c.grant(&sa, &fl.id, "owns", &c.admin).await;
    let j = problem(&r, 422, "invalid_field");
    assert_eq!(j["errors"][0]["pointer"], "/purpose", "{j}");
}

#[tokio::test]
async fn a_granted_scope_needs_the_grant_of_its_purpose() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let sa = c.account("operator").await;
    let over = |r: &Reply, i: usize| {
        let j = problem(r, 422, "invalid_field");
        assert_eq!(j["errors"][0]["pointer"], format!("/scopes/{i}"), "{j}");
        assert_eq!(j["errors"][0]["code"], "scope_exceeds_holder", "{j}");
    };
    over(&c.token(&sa, &["read", "runs:report"]).await, 1);
    over(&c.token(&sa, &["stations:serve"]).await, 0);
    c.ok(c.grant(&sa, &fl.id, "runs", &c.admin).await, 200);
    let t = c.ok(c.token(&sa, &["read", "runs:report"]).await, 201);
    assert_eq!(t["scopes"], json!(["read", "runs:report"]));
    // a runs grant does not reach stations:serve, and the account stays a viewer
    over(&c.token(&sa, &["read", "stations:serve"]).await, 1);
    over(&c.token(&sa, &["work", "runs:report"]).await, 0);
    // the token authenticates as the account
    let me = c.ok(c.get("/me", s(&t["secret"])).await, 200);
    assert_eq!(me["id"], sa.as_str());
    // a User's tokens never carry a granted scope, an admin's neither
    over(
        &c.post(
            "/me/api_tokens",
            &c.admin,
            json!({"name": "t", "scopes": ["read", "runs:report"]}),
        )
        .await,
        1,
    );
    // a Station Worker's neither
    let worker_sa = insert_service_account(
        &c.app.db,
        Some(fl.s("manager").parse().unwrap()),
        None,
        "active",
        c.owner,
    )
    .await;
    over(
        &c.token(&worker_sa.to_string(), &["read", "runs:report"])
            .await,
        1,
    );
}

// ---------------------------------------------------------------- step 2: the runs list of a Floor

#[tokio::test]
async fn the_runs_list_holds_the_open_items_of_every_revision_of_the_floor_and_nothing_else() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let wo1 = c.submit(&fl, None).await;
    let wo1_id = s(&wo1["id"]);
    let kid = c.child(&fl, wo1_id).await;
    let kid_id = s(&kid["id"]);
    // a second Revision with Work open at once: Work Orders stay on the Revision they were submitted to
    let fl2 = c.fork(&fl).await;
    let wo2 = c.submit(&fl2, Some(&fl2.rev)).await;
    let wo2_id = s(&wo2["id"]);
    // another Floor's Work is not in the list
    let other = c.floor().await;
    let wo3 = c.submit(&other, None).await;
    let runner = c.infra(&fl.id, "runs").await;

    let lines = c.runs(&fl.id, &runner.token, 50).await;
    let ids: Vec<&str> = lines.iter().map(|l| s(&l["work_item_id"])).collect();
    assert_eq!(ids, [wo1_id, kid_id, wo2_id], "created_at, id order");
    assert!(!ids.contains(&s(&wo3["id"])));
    assert_eq!(
        c.run_ids(&other.id, &runner.token).await,
        [s(&wo3["id"])],
        "the other Floor's list is its own"
    );

    let by_id = |id: &str| lines.iter().find(|l| l["work_item_id"] == id).unwrap();
    let l1 = by_id(wo1_id);
    assert_eq!(l1["work_order_id"], wo1_id);
    assert_eq!(l1["floor_revision_id"], fl.rev.as_str());
    assert_eq!(l1["revision_number"], 1);
    assert_eq!(l1["supplying_station_id"], fl.s("manager"));
    assert_eq!(l1["station_name"], "manager");
    assert_eq!(l1["profile"], Value::Null);
    assert_eq!(l1["harness"], Value::Null, "a Station without profiles");
    assert_eq!(l1["state"], "in_handoff");
    assert_eq!(l1["wanted"], wo1["wanted"]);
    assert_eq!(l1["actual"], Value::Null);
    let lk = by_id(kid_id);
    assert_eq!(
        lk["work_order_id"], wo1_id,
        "a child is of its root's Floor"
    );
    assert_eq!(lk["floor_revision_id"], fl.rev.as_str());
    assert_eq!(lk["supplying_station_id"], fl.s("impl-manager"));
    assert_eq!(lk["station_name"], "impl-manager");
    let l2 = by_id(wo2_id);
    assert_eq!(l2["floor_revision_id"], fl2.rev.as_str());
    assert_eq!(l2["revision_number"], 2);
    assert_eq!(
        l2["supplying_station_id"],
        fl2.s("manager"),
        "the new Revision's own Station"
    );
    assert_ne!(fl2.s("manager"), fl.s("manager"));
    assert_eq!(l2["station_name"], "manager");
    assert_eq!(l2["profile"], "deep", "the recommended profile");
    assert_eq!(l2["harness"], "claude_code");

    // `actual` as reported; the same line shape as on the Work Item
    let r = c
        .report(
            kid_id,
            fl.w("impl-manager"),
            json!({"value": "running", "run": 1}),
        )
        .await;
    let reported = c.ok(r, 200);
    let lk = c
        .runs(&fl.id, &runner.token, 50)
        .await
        .into_iter()
        .find(|l| l["work_item_id"] == kid_id)
        .unwrap();
    assert_eq!(lk["actual"], reported["actual"]);
    assert_eq!(lk["actual"]["run"], 1);
}

#[tokio::test]
async fn a_finished_item_stays_in_the_runs_list_until_its_runner_is_reported_stopped() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let wo = c.submit(&fl, None).await;
    let wo_id = s(&wo["id"]);
    let kid = c.child(&fl, wo_id).await;
    let kid_id = s(&kid["id"]);
    let w = fl.w("impl-manager");
    c.ok(c.report(kid_id, w, json!({"value": "running"})).await, 200);
    // stopped while still wanted: the runner may be gone, the item is not finished
    c.ok(c.report(kid_id, w, json!({"value": "stopped"})).await, 200);
    assert!(
        c.run_ids(&fl.id, &c.viewer)
            .await
            .contains(&kid_id.to_owned())
    );

    let r = c
        .post(
            &format!("/work_items/{kid_id}/cancel"),
            fl.w("manager"),
            json!({}),
        )
        .await;
    let cancelled = c.ok(r, 200);
    assert_eq!(cancelled["wanted"]["value"], "stopped");
    // finished, but reported stopped before it was: gone from the list, since nothing is left to stop
    assert_eq!(c.run_ids(&fl.id, &c.viewer).await, [wo_id]);

    c.ok(
        c.report(wo_id, fl.w("manager"), json!({"value": "suspended"}))
            .await,
        200,
    );
    let r = c
        .post(&format!("/work_items/{wo_id}/cancel"), &c.member, json!({}))
        .await;
    c.ok(r, 200);
    // finished and its runner not yet reported stopped
    assert_eq!(c.run_ids(&fl.id, &c.viewer).await, [wo_id]);
    c.ok(
        c.report(wo_id, fl.w("manager"), json!({"value": "crashed"}))
            .await,
        200,
    );
    assert_eq!(c.run_ids(&fl.id, &c.viewer).await, [wo_id]);
    c.ok(
        c.report(wo_id, fl.w("manager"), json!({"value": "stopped"}))
            .await,
        200,
    );
    assert!(c.run_ids(&fl.id, &c.viewer).await.is_empty());
}

#[tokio::test]
async fn the_runs_list_is_paged() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let mut want = Vec::new();
    for _ in 0..3 {
        let wo = c.submit(&fl, None).await;
        want.push(s(&wo["id"]).to_owned());
        let kid = c.child(&fl, s(&wo["id"])).await;
        want.push(s(&kid["id"]).to_owned());
    }
    let one_by_one: Vec<String> = c
        .runs(&fl.id, &c.viewer, 1)
        .await
        .iter()
        .map(|l| s(&l["work_item_id"]).to_owned())
        .collect();
    assert_eq!(one_by_one, want);
    let by_four = c.runs(&fl.id, &c.viewer, 4).await;
    assert_eq!(by_four.len(), 6);
    // a cursor belongs to its Floor
    let other = c.floor().await;
    let page = c.ok(c.runs_page(&fl.id, &c.viewer, "?limit=1").await, 200);
    let after = s(&page["next_cursor"]).to_owned();
    problem(
        &c.runs_page(&other.id, &c.viewer, &format!("?after={after}"))
            .await,
        400,
        "invalid_cursor",
    );
}

#[tokio::test]
async fn who_may_read_the_runs_list() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let other = c.floor().await;
    let wo = c.submit(&fl, None).await;
    let runner = c.infra(&fl.id, "runs").await;
    let server = c.infra(&fl.id, "serves").await;
    for t in [
        c.viewer.as_str(),
        c.member.as_str(),
        c.admin.as_str(),
        runner.token.as_str(),
        server.token.as_str(),
    ] {
        assert_eq!(c.run_ids(&fl.id, t).await, [s(&wo["id"])]);
    }
    // a grant of Floor A gives no right on Floor B; its account reads B as any viewer does (ADR-0024)
    c.ok(c.runs_page(&other.id, &runner.token, "").await, 200);
    // a Station Worker sees only its Station's items: not the list, not even of its own Floor
    for t in [fl.w("manager"), fl.w("impl-manager")] {
        problem(&c.runs_page(&fl.id, t, "").await, 403, "forbidden");
    }
    // `read` is needed: a token with only the granted scope may not
    let sa = c.account("runs-only").await;
    c.ok(c.grant(&sa, &fl.id, "runs", &c.admin).await, 200);
    let t = c.ok(c.token(&sa, &["runs:report"]).await, 201);
    problem(
        &c.runs_page(&fl.id, s(&t["secret"]), "").await,
        403,
        "forbidden",
    );
    problem(
        &c.runs_page(&Uuid::now_v7().to_string(), &c.viewer, "")
            .await,
        404,
        "not_found",
    );
    let r = c
        .app
        .request(
            Method::GET,
            &format!("/rest/v1/floors/{}/runs", fl.id),
            &[],
            None,
        )
        .await;
    assert_eq!(r.status, 401);
}

#[tokio::test]
async fn the_account_that_runs_the_floor_reads_the_runtime_of_the_revision_of_its_items() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let runtime = json!({"docker": {"image": "runner:1"}});
    c.ok(
        c.call(
            Method::PATCH,
            &format!("/floor_revisions/{}", fl.rev),
            &c.admin,
            Some(json!({"runtime": runtime})),
        )
        .await,
        200,
    );
    c.submit(&fl, None).await;
    let runner = c.infra(&fl.id, "runs").await;
    let items = c.runs(&fl.id, &runner.token, 10).await;
    let rev = s(&items[0]["floor_revision_id"]).to_owned();
    let r = c.ok(
        c.get(&format!("/floor_revisions/{rev}"), &runner.token)
            .await,
        200,
    );
    assert_eq!(r["runtime"], runtime);
}

// ---------------------------------------------------------------- step 3: actual by the account that runs the Floor

/// The `actual_changed` events of a Work Order, by seq, as History shows them.
async fn actual_events(c: &Ctx, wo: &str) -> Vec<Value> {
    let page = c.ok(
        c.get(&format!("/work_orders/{wo}/history?limit=200"), &c.admin)
            .await,
        200,
    );
    page["data"]
        .as_array()
        .unwrap()
        .iter()
        .filter(|e| e["kind"] == "actual_changed")
        .cloned()
        .collect()
}

#[tokio::test]
async fn the_account_that_runs_the_floor_reports_actual_as_itself() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let wo = c.submit(&fl, None).await;
    let wo_id = s(&wo["id"]);
    let kid = c.child(&fl, wo_id).await;
    let kid_id = s(&kid["id"]);
    let runner = c.infra(&fl.id, "runs").await;
    let name = s(&c.ok(c.get("/me", &runner.token).await, 200)["name"]).to_owned();

    // a Work Order and a child alike: the Floor of a child is its Work Order's
    for id in [wo_id, kid_id] {
        let r = c
            .report(id, &runner.token, json!({"value": "running", "run": 1}))
            .await;
        let item = c.ok(r, 200);
        assert_eq!(item["actual"]["value"], "running");
        assert_eq!(item["actual"]["run"], 1);
    }
    // and a Worker of the supplying Station still may, for one release
    let r = c
        .report(
            kid_id,
            fl.w("impl-manager"),
            json!({"value": "waiting", "waiting_for": "worker"}),
        )
        .await;
    c.ok(r, 200);

    let ev = actual_events(&c, wo_id).await;
    assert_eq!(ev.len(), 3, "{ev:?}");
    for e in &ev[..2] {
        assert_eq!(e["actor_kind"], "service_account");
        assert_eq!(e["actor_service_account_id"], runner.id.as_str());
        assert_eq!(
            e["actor_station_id"],
            Value::Null,
            "the operator acts as itself"
        );
        assert_eq!(e["actor_name"], name.as_str());
    }
    assert_eq!(ev[2]["actor_kind"], "service_account");
    assert_eq!(ev[2]["actor_station_id"], fl.s("impl-manager"));
    assert_ne!(ev[2]["actor_service_account_id"], runner.id.as_str());
}

#[tokio::test]
async fn who_may_report_actual() {
    let c = Ctx::new().await;
    let a = c.floor().await;
    let b = c.floor().await;
    let wo_a = c.submit(&a, None).await;
    let wo_b = c.submit(&b, None).await;
    let (ia, ib) = (s(&wo_a["id"]), s(&wo_b["id"]));
    let runner = c.infra(&a.id, "runs").await;
    let server = c.infra(&a.id, "serves").await;
    let body = json!({"value": "running"});
    let refused = |r: Reply| problem(&r, 403, "forbidden");

    // a runs grant of Floor A gives nothing on Floor B
    refused(c.report(ib, &runner.token, body.clone()).await);
    // a serves grant does not report actual
    refused(c.report(ia, &server.token, body.clone()).await);
    // a runs grant used with a token without runs:report
    let t = c.ok(c.token(&runner.id, &["read"]).await, 201);
    refused(c.report(ia, s(&t["secret"]), body.clone()).await);
    // Users never, nor a viewer account without a grant
    let plain = c.account("plain").await;
    let plain = c.ok(c.token(&plain, &["read"]).await, 201);
    for t in [
        c.viewer.as_str(),
        c.member.as_str(),
        c.admin.as_str(),
        s(&plain["secret"]),
    ] {
        refused(c.report(ia, t, body.clone()).await);
    }
    // a Worker of another Station, of this Floor or another, does not even see the item
    for t in [b.w("manager"), a.w("impl-manager")] {
        problem(&c.report(ia, t, body.clone()).await, 404, "not_found");
    }
    // the grant is taken back: refused from the next request on, with the same token
    c.ok(c.report(ia, &runner.token, body.clone()).await, 200);
    let path = format!("/service_accounts/{}/floor_grants/{}", runner.id, a.id);
    c.ok(c.call(Method::DELETE, &path, &c.admin, None).await, 204);
    refused(
        c.report(ia, &runner.token, json!({"value": "stopped"}))
            .await,
    );
    // and a grant changed to serves reports nothing either
    c.ok(c.grant(&runner.id, &a.id, "serves", &c.admin).await, 200);
    refused(
        c.report(ia, &runner.token, json!({"value": "stopped"}))
            .await,
    );
    assert_eq!(actual_events(&c, ia).await.len(), 1);
    assert!(actual_events(&c, ib).await.is_empty());
}

#[tokio::test]
async fn a_report_for_an_older_run_is_refused_whoever_reports() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let wo = c.submit(&fl, None).await;
    let id = s(&wo["id"]);
    let runner = c.infra(&fl.id, "runs").await;
    let worker = fl.w("manager");

    c.ok(
        c.report(id, worker, json!({"value": "running", "run": 2}))
            .await,
        200,
    );
    let r = c
        .report(id, &runner.token, json!({"value": "running", "run": 1}))
        .await;
    problem(&r, 409, "conflict");
    c.ok(
        c.report(id, &runner.token, json!({"value": "running", "run": 3}))
            .await,
        200,
    );
    let r = c
        .report(id, worker, json!({"value": "running", "run": 2}))
        .await;
    problem(&r, 409, "conflict");
    // the session of an older run is refused too: the runner reports through its Station's Worker, as before
    let r = c
        .call(
            Method::PUT,
            &format!("/work_items/{id}/session"),
            worker,
            Some(json!({"status": "working", "run": 2})),
        )
        .await;
    problem(&r, 409, "conflict");
    // the account that runs the Floor does not report the session: that is the runner's
    let r = c
        .call(
            Method::PUT,
            &format!("/work_items/{id}/session"),
            &runner.token,
            Some(json!({"status": "working", "run": 3})),
        )
        .await;
    problem(&r, 403, "forbidden");
    // the same report again, from the other reporter, changes nothing and writes no event
    let before = actual_events(&c, id).await.len();
    c.ok(
        c.report(id, worker, json!({"value": "running", "run": 3}))
            .await,
        200,
    );
    assert_eq!(actual_events(&c, id).await.len(), before);
    assert_eq!(
        c.ok(c.get(&format!("/work_items/{id}"), &c.admin).await, 200)["actual"]["run"],
        3
    );
}

// ---------------------------------------------------------------- step 4: Station Worker tokens on request

async fn worker_token(c: &Ctx, station: &str, t: &str) -> Reply {
    c.call(
        Method::POST,
        &format!("/stations/{station}/worker_tokens"),
        t,
        None,
    )
    .await
}

#[tokio::test]
async fn the_account_that_serves_a_floor_gets_short_lived_worker_tokens_for_its_stations() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let wo = c.submit(&fl, None).await;
    let wo_id = s(&wo["id"]);
    let server = c.infra(&fl.id, "serves").await;
    let station = fl.s("manager");

    let before = time::OffsetDateTime::now_utc();
    let t = c.ok(worker_token(&c, station, &server.token).await, 201);
    assert_eq!(t["kind"], "api_token");
    assert_eq!(t["scopes"], json!(["read", "work"]));
    assert_eq!(t["station_id"], station);
    assert_eq!(t["floor_revision_id"], fl.rev.as_str());
    assert_eq!(t["holder"]["kind"], "service_account");
    let expires = time::OffsetDateTime::parse(
        s(&t["expires_at"]),
        &time::format_description::well_known::Rfc3339,
    )
    .unwrap();
    let ttl = expires - before;
    assert!(
        ttl > time::Duration::hours(23)
            && ttl <= time::Duration::hours(24) + time::Duration::minutes(1),
        "{ttl}"
    );
    let secret = s(&t["secret"]).to_owned();
    let worker_id = s(&t["holder"]["id"]).to_owned();

    // it is a Worker of that Station only, made by the serving account: the child it orders is not its to report on
    let me = c.ok(c.get("/me", &secret).await, 200);
    assert_eq!(me["id"], worker_id.as_str());
    assert_eq!(me["station_id"], station);
    assert_eq!(me["role"], Value::Null);
    assert_eq!(me["created_by_id"], server.id.as_str());
    c.ok(c.get(&format!("/work_items/{wo_id}"), &secret).await, 200);
    let kid = c.child(&fl, wo_id).await;
    problem(
        &c.call(
            Method::PUT,
            &format!("/work_items/{}/session", s(&kid["id"])),
            &secret,
            Some(json!({"status": "working"})),
        )
        .await,
        403,
        "forbidden",
    );
    // History names the Station's Worker, as for any Station Worker
    let r = c
        .call(
            Method::PUT,
            &format!("/work_items/{wo_id}/session"),
            &secret,
            Some(json!({"status": "working"})),
        )
        .await;
    c.ok(r, 200);
    let page = c.ok(
        c.get(&format!("/work_orders/{wo_id}/history?limit=200"), &c.admin)
            .await,
        200,
    );
    let ev = page["data"]
        .as_array()
        .unwrap()
        .iter()
        .find(|e| e["kind"] == "session_changed")
        .unwrap()
        .clone();
    assert_eq!(ev["actor_service_account_id"], worker_id.as_str());
    assert_eq!(ev["actor_station_id"], station);

    // asking again: the same Worker, a new token
    let t2 = c.ok(worker_token(&c, station, &server.token).await, 201);
    assert_eq!(t2["holder"]["id"], worker_id.as_str());
    assert_ne!(t2["secret"], t["secret"]);
    assert_ne!(t2["id"], t["id"]);
    // another Station gets its own Worker
    let t3 = c.ok(
        worker_token(&c, fl.s("impl-manager"), &server.token).await,
        201,
    );
    assert_ne!(t3["holder"]["id"], worker_id.as_str());
    // the same request with the same key is answered as the first time (ADR-0006)
    let auth = format!("Bearer {}", server.token);
    let h = [
        ("authorization", auth.as_str()),
        ("idempotency-key", "same"),
    ];
    let path = format!("/rest/v1/stations/{station}/worker_tokens");
    let r1 = c.app.request(Method::POST, &path, &h, None).await;
    let r2 = c.app.request(Method::POST, &path, &h, None).await;
    assert_eq!(c.ok(r1, 201), c.ok(r2, 201));

    // an expired token is refused like any other
    sqlx::query("UPDATE api_tokens SET expires_at = now() - interval '1 second' WHERE id = $1")
        .bind(s(&t["id"]).parse::<Uuid>().unwrap())
        .execute(&c.app.db.pool)
        .await
        .unwrap();
    assert_eq!(c.get("/me", &secret).await.status, 401);
    c.ok(c.get("/me", s(&t2["secret"])).await, 200);
}

#[tokio::test]
async fn worker_tokens_reach_the_stations_of_every_revision_of_the_floor() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    c.submit(&fl, None).await;
    let fl2 = c.fork(&fl).await;
    let wo2 = c.submit(&fl2, Some(&fl2.rev)).await;
    let server = c.infra(&fl.id, "serves").await;
    let t = c.ok(worker_token(&c, fl2.s("manager"), &server.token).await, 201);
    assert_eq!(t["floor_revision_id"], fl2.rev.as_str());
    let r = c
        .call(
            Method::PUT,
            &format!("/work_items/{}/session", s(&wo2["id"])),
            s(&t["secret"]),
            Some(json!({"status": "working"})),
        )
        .await;
    c.ok(r, 200);
}

#[tokio::test]
async fn who_may_get_worker_tokens() {
    let c = Ctx::new().await;
    let a = c.floor().await;
    let b = c.floor().await;
    let server = c.infra(&a.id, "serves").await;
    let runner = c.infra(&a.id, "runs").await;
    let station = a.s("manager");
    // a serves grant of Floor A gives nothing on Floor B
    problem(
        &worker_token(&c, b.s("manager"), &server.token).await,
        403,
        "forbidden",
    );
    // a runs grant cannot get Worker tokens
    problem(
        &worker_token(&c, station, &runner.token).await,
        403,
        "forbidden",
    );
    // the serving account with a token without stations:serve
    let t = c.ok(c.token(&server.id, &["read"]).await, 201);
    problem(
        &worker_token(&c, station, s(&t["secret"])).await,
        403,
        "forbidden",
    );
    // Users (admins included) and Station Workers never
    for t in [
        c.viewer.as_str(),
        c.member.as_str(),
        c.admin.as_str(),
        a.w("manager"),
    ] {
        problem(&worker_token(&c, station, t).await, 403, "forbidden");
    }
    problem(
        &worker_token(&c, &Uuid::now_v7().to_string(), &server.token).await,
        404,
        "not_found",
    );
    // none of the refusals made a Worker
    let n: i64 = sqlx::query_scalar(
        "SELECT count(*) FROM service_accounts WHERE station_id = ANY($1) AND created_by_kind = 'service_account'",
    )
    .bind(vec![
        station.parse::<Uuid>().unwrap(),
        b.s("manager").parse::<Uuid>().unwrap(),
    ])
    .fetch_one(&c.app.db.pool)
    .await
    .unwrap();
    assert_eq!(n, 0);
    // the Worker it made, deactivated by an admin, is not replaced behind the admin's back
    let t = c.ok(worker_token(&c, station, &server.token).await, 201);
    sqlx::query("UPDATE service_accounts SET status = 'deactivated' WHERE id = $1")
        .bind(s(&t["holder"]["id"]).parse::<Uuid>().unwrap())
        .execute(&c.app.db.pool)
        .await
        .unwrap();
    problem(
        &worker_token(&c, station, &server.token).await,
        409,
        "conflict",
    );
    // the grant taken back: refused at once
    let path = format!("/service_accounts/{}/floor_grants/{}", server.id, a.id);
    c.ok(c.call(Method::DELETE, &path, &c.admin, None).await, 204);
    problem(
        &worker_token(&c, a.s("impl-manager"), &server.token).await,
        403,
        "forbidden",
    );
}

#[tokio::test]
async fn an_item_finished_before_any_report_is_not_in_the_runs_list() {
    let c = Ctx::new().await;
    let fl = c.floor().await;
    let wo = c.submit(&fl, None).await;
    let wo_id = s(&wo["id"]);
    let quiet = c.child(&fl, wo_id).await;
    let running = c.child(&fl, wo_id).await;
    let (q, r) = (s(&quiet["id"]), s(&running["id"]));
    c.ok(
        c.report(r, fl.w("impl-manager"), json!({"value": "running"}))
            .await,
        200,
    );
    for id in [q, r] {
        let x = c
            .post(
                &format!("/work_items/{id}/cancel"),
                fl.w("manager"),
                json!({}),
            )
            .await;
        assert_eq!(c.ok(x, 200)["wanted"]["value"], "stopped");
    }
    // nothing was ever reported for `quiet`, so nothing is left to remove; `running` still has an actor
    assert_eq!(c.run_ids(&fl.id, &c.viewer).await, [wo_id, r]);
}
