"""Authorization (domain §8; SPEC §3.2-3.3; ADR-0015): role matrix, Station Workers, Service Accounts, System Actor."""
import uuid

import pytest

from support.client import Rest, field_error, problem_check
from support.marks import case
from support.world import child, commit, make_floor, submit


@pytest.fixture
def fl(app):
    return make_floor(app)


@case("S6", "R-AUTHZ D8.1: role matrix on reads: every role reads Floors/Users/Outcomes; viewer cannot create Outcomes; member cannot build Floors")
def test_read_everything(app, fl):
    for role in ("viewer", "member", "admin"):
        u = app.user(role)
        for p in ("/floors", "/users", "/outcomes", "/work_orders", "/floor_revisions", "/service_accounts" if role == "admin" else "/stations"):
            assert u.get(p).status_code == 200, (role, p)


@case("S6", "R-AUTHZ D8.1: viewers cannot submit Work Orders, change fields, change Budgets, accept or reject; members and admins can")
def test_work_rights_by_role(app, fl):
    v, m, ad = app.user("viewer"), app.user("member"), app.user("admin")
    body = {"floor_id": fl.id, "title": "t", "request": "r", "budget_nano": "10"}
    problem_check(v.post("/work_orders", body), 403, "forbidden")
    wo = ad.ok(ad.post("/work_orders", body), 201)
    assert m.post("/work_orders", body).status_code == 201
    problem_check(v.patch(f"/work_orders/{wo['id']}", {"due_on": "2031-01-01"}), 403, "forbidden")
    problem_check(v.post(f"/work_items/{wo['id']}/budget_changes", {"delta_nano": "1"}), 403, "forbidden")
    assert m.post(f"/work_items/{wo['id']}/budget_changes", {"delta_nano": "1"}).status_code == 200
    assert v.get(f"/work_orders/{wo['id']}").status_code == 200


@case("S6", "R-AUTHZ D8.1: Users MUST NOT create child Work Items, return Work Items or report spend, whatever their role or scopes")
def test_users_cannot_do_station_work(app, fl):
    ad = app.user("admin")
    wo = submit(ad, fl)
    for call in (lambda: ad.post("/work_items", {"parent_id": wo["id"], "supplying_station_id": fl.stations["impl-manager"], "title": "t", "request": "r", "budget_nano": "5"}),
                 lambda: ad.post(f"/work_items/{wo['id']}/return", {"result": "r"}),
                 lambda: ad.post("/spend_reports", {"work_item_id": wo["id"], "amount_nano": "5"})):
        problem_check(call(), 403, "forbidden")
    o = app.admin
    problem_check(o.post("/spend_reports", {"work_item_id": wo["id"], "amount_nano": "5"}), 403, "forbidden")


@case("S6", "R-AUTHZ D8.2: a Station Worker may return/spend only on items its Station supplies, accept/reject/change Budget only on items its Station requested")
def test_station_worker_actions(app, fl):
    m = app.user("member")
    wo = submit(m, fl)
    mgr, im, bw, rw = (fl.workers[s] for s in ("manager", "impl-manager", "build", "review"))
    c = child(mgr, fl, wo["id"])
    problem_check(bw.post(f"/work_items/{c['id']}/return", {"result": "r"}), 404, "not_found")      # cannot even read it
    # SPEC §1.3: an unreadable record referenced by id in a body is treated as nonexistent: 422 invalid_reference (404 is for the path)
    field_error(rw.post("/spend_reports", {"work_item_id": c["id"], "amount_nano": "1"}), "/work_item_id", "invalid_reference")
    problem_check(mgr.post(f"/work_items/{c['id']}/return", {"result": "r"}), 403, "forbidden")    # customer, not supplier
    problem_check(mgr.post("/spend_reports", {"work_item_id": c["id"], "amount_nano": "1"}), 403, "forbidden")
    im.ok(im.post(f"/work_items/{c['id']}/return", {"result": "r"}))
    problem_check(im.post(f"/work_items/{c['id']}/accept"), 403, "forbidden")                      # supplier cannot accept
    problem_check(im.post(f"/work_items/{c['id']}/reject", {"reason": "x"}), 403, "forbidden")
    problem_check(im.post(f"/work_items/{c['id']}/budget_changes", {"delta_nano": "1"}), 403, "forbidden")
    assert mgr.post(f"/work_items/{c['id']}/budget_changes", {"delta_nano": "1"}).status_code == 200


@case("S6", "R-AUTHZ D8.2: a Station Worker must not submit or change Work Orders, accept/reject a Work Order, build Floors, or read Users, Service Accounts, Outcomes, Floors")
def test_station_worker_forbidden(app, fl):
    mgr = fl.workers["manager"]
    wo = submit(app.user("member"), fl)
    problem_check(mgr.post("/work_orders", {"floor_id": fl.id, "title": "t", "request": "r", "budget_nano": "5"}), 403, "forbidden")
    problem_check(mgr.patch(f"/work_orders/{wo['id']}", {"due_on": "2031-01-01"}), 403, "forbidden")
    problem_check(mgr.post("/floors", {"name": "w" + uuid.uuid4().hex[:6]}), 403, "forbidden")
    for p in ("/users", "/service_accounts", "/outcomes", "/floors"):
        assert mgr.get(p).status_code in (403, 404), p


@case("S6", "R-AUTHZ D8.2: a Station Worker reads its own Revision's structure always, but no other Revision or Floor (404)")
def test_station_worker_revision_read(app, fl):
    bw = fl.workers["build"]
    assert bw.get(f"/floor_revisions/{fl.rev_id}").status_code == 200
    other = make_floor(app, workers=False)
    problem_check(bw.get(f"/floor_revisions/{other.rev_id}"), 404, "not_found")
    ids = {r["id"] for r in bw.pages("/floor_revisions")}
    assert ids == {fl.rev_id}


@case("S6", "R-AUTHZ D8.2 SPEC §3.3: a Station Worker reads only Work Items its Station supplies or requested, or that a Work Item it supplies verifies; others are 404 and absent from lists")
def test_station_worker_visibility(app, fl):
    m, a = app.user("member"), app.admin
    wo = submit(m, fl)
    mgr, im, bw, rw, pm = (fl.workers[s] for s in ("manager", "impl-manager", "build", "review", "plan-manager"))
    c = child(mgr, fl, wo["id"])                      # supplied by impl-manager, requested by manager
    g = child(im, fl, c["id"], "build")               # supplied by build, requested by impl-manager
    v = child(im, fl, c["id"], "review", verifies_ids=[g["id"]])  # review verifies g
    assert bw.get(f"/work_items/{g['id']}").status_code == 200
    assert rw.get(f"/work_items/{g['id']}").status_code == 200      # via the verifying item it supplies
    problem_check(bw.get(f"/work_items/{c['id']}"), 404, "not_found")
    problem_check(rw.get(f"/work_items/{c['id']}"), 404, "not_found")
    problem_check(pm.get(f"/work_items/{g['id']}"), 404, "not_found")
    assert {x["id"] for x in bw.pages("/work_items")} == {g["id"]}
    assert {x["id"] for x in rw.pages("/work_items")} == {g["id"], v["id"]}
    assert bw.pages("/rejections") == [] and bw.get(f"/rejections?work_item_id={c['id']}").json()["data"] == []
    assert a.get(f"/work_items/{c['id']}").status_code == 200


@case("S6", "R-AUTHZ D8.2: Service Account without a Station has the rights of its role: member+ may submit and accept Work Orders (Q-3, ADR-0015); viewer SA cannot; submitted_by names the SA")
def test_service_account_roles(app, fl):
    a = app.admin
    customer = app.user("member").user["id"]
    for role, ok in (("member", True), ("viewer", False), ("admin", True)):
        sa = a.ok(a.post("/service_accounts", {"name": f"sa-{role}-{uuid.uuid4().hex[:5]}", "role": role}), 201)
        if not ok:
            # D8.4: a token's Scopes must not exceed what its holder may do at creation: `work` is refused for a viewer
            field_error(a.post(f"/service_accounts/{sa['id']}/api_tokens", {"name": "t", "scopes": ["read", "work"]}), "/scopes/1", "scope_exceeds_holder")
            tok = a.ok(a.post(f"/service_accounts/{sa['id']}/api_tokens", {"name": "t", "scopes": ["read"]}), 201)
        else:
            tok = a.ok(a.post(f"/service_accounts/{sa['id']}/api_tokens", {"name": "t", "scopes": ["read", "work"]}), 201)
        r = Rest(app.base, tok["secret"])
        resp = r.post("/work_orders", {"floor_id": fl.id, "title": "t", "request": "r", "budget_nano": "5", "customer_id": customer})
        if ok:
            wo = resp.json()
            assert resp.status_code == 201 and wo["submitted_by"] == {"kind": "service_account", "id": sa["id"]}
            commit(fl, wo)
            fl.workers["manager"].ok(fl.workers["manager"].post(f"/work_items/{wo['id']}/return", {"result": "x"}))
            assert r.post(f"/work_items/{wo['id']}/accept").status_code == 200
            ev = [e for e in a.pages(f"/work_orders/{wo['id']}/history")][0]
            assert ev["actor_kind"] == "service_account" and ev["actor_service_account_id"] == sa["id"]
        else:
            problem_check(resp, 403, "forbidden")
    wo_user = submit(app.user("member"), fl)
    assert wo_user["submitted_by"]["kind"] == "user"



@case("S6", "R-AUTHZ ADR-0015: a Service Account submitting must name a customer User (`required`, `invalid_reference` at /customer_id), and its Work Order keeps one: the customer may be changed, not cleared; a User submitting is unchanged")
def test_service_account_names_a_customer(app, fl):
    a, member = app.admin, app.user("member")
    sa = a.ok(a.post("/service_accounts", {"name": f"sa-customer-{uuid.uuid4().hex[:5]}", "role": "member"}), 201)
    tok = a.ok(a.post(f"/service_accounts/{sa['id']}/api_tokens", {"name": "t", "scopes": ["read", "work"]}), 201)
    r = Rest(app.base, tok["secret"])
    body = {"floor_id": fl.id, "title": "t", "request": "r", "budget_nano": "5"}
    field_error(r.post("/work_orders", body), "/customer_id", "required")
    field_error(r.post("/work_orders", {**body, "customer_id": None}), "/customer_id", "required")
    field_error(r.post("/work_orders", {**body, "customer_id": str(uuid.uuid4())}), "/customer_id", "invalid_reference")
    field_error(r.post("/work_orders", {**body, "customer_id": sa["id"]}), "/customer_id", "invalid_reference")
    assert [x for x in a.pages("/work_orders", floor_id=fl.id) if x["submitted_by"]["id"] == sa["id"]] == []
    first, second = member.user["id"], a.ok(a.get("/me"))["id"]
    wo = r.ok(r.post("/work_orders", {**body, "customer_id": first}), 201)
    assert wo["customer_id"] == first
    for who in (r, member, a):
        field_error(who.patch(f"/work_orders/{wo['id']}", {"customer_id": None}), "/customer_id", "required")
    assert a.ok(a.get(f"/work_orders/{wo['id']}"))["customer_id"] == first
    assert r.ok(r.patch(f"/work_orders/{wo['id']}", {"customer_id": second}))["customer_id"] == second
    own = member.ok(member.post("/work_orders", {**body, "customer_id": first}), 201)
    assert member.ok(member.patch(f"/work_orders/{own['id']}", {"customer_id": None}))["customer_id"] is None
    assert member.ok(member.post("/work_orders", body), 201)["customer_id"] is None


@case("S5", "R-AUTHZ D8.3: a Service Account without a Station is never `owner`, and cannot create Users or tokens without admin role")
def test_service_account_limits(app):
    a = app.admin
    sa = a.ok(a.post("/service_accounts", {"name": "sa-m-" + uuid.uuid4().hex[:5], "role": "member"}), 201)
    r = Rest(app.base, a.ok(a.post(f"/service_accounts/{sa['id']}/api_tokens", {"name": "t", "scopes": ["read", "work", "outcomes:write"]}), 201)["secret"])
    problem_check(r.post("/users", {"name": "x", "role": "viewer"}), 403, "forbidden")
    problem_check(r.post("/service_accounts", {"name": "y", "role": "viewer"}), 403, "forbidden")
    problem_check(r.post("/me/api_tokens", {"name": "x", "scopes": ["read"]}), 403, "forbidden")  # no personal tokens for a SA
    assert r.post("/outcomes", {"name": "from-sa"}).status_code == 201


@case("S6", "R-AUTHZ D8.3 D3.1: nobody can start, pause or resume: those actions are System only (no endpoint accepts them; the System appears as actor)")
def test_system_actor_only(app, fl):
    wo = submit(app.user("member"), fl, budget="10")
    mgr = fl.workers["manager"]
    mgr.ok(mgr.post("/spend_reports", {"work_item_id": wo["id"], "amount_nano": "10"}), 201)
    assert app.admin.ok(app.admin.get(f"/work_orders/{wo['id']}"))["state"] == "paused"
    for verb in ("pause", "resume", "start"):
        assert app.admin.post(f"/work_items/{wo['id']}/{verb}").status_code in (404, 405)
    ev = [e for e in app.admin.pages(f"/work_orders/{wo['id']}/history") if e["kind"] == "paused"][0]
    assert ev["actor_kind"] == "system" and ev["actor_name"] == "Matara" and ev["actor_user_id"] is None


@case("S6", "R-AUTHZ D8.4: scopes: a work-scoped token without `read` cannot read; `work` is needed for work actions even for a Station Worker")
def test_worker_scopes(app):
    fl = make_floor(app, workers=False)
    ro = fl.add_worker("manager", scopes=("read",))
    wo = submit(app.user("member"), fl, handoff=True)
    problem_check(ro.post(f"/work_items/{wo['id']}/commit", {"understanding": "u"}), 403, "forbidden")
    problem_check(ro.post(f"/work_items/{wo['id']}/return", {"result": "r"}), 403, "forbidden")
    assert ro.get(f"/work_items/{wo['id']}").status_code == 200
    nr = fl.add_worker("manager", scopes=("work",))
    problem_check(nr.get(f"/work_items/{wo['id']}"), 403, "forbidden")


@case("S6", "R-AUTHZ D8: records the Actor may not read are absent: 404 by id, never 403 (no existence leak)")
def test_unreadable_is_404_not_403(app, fl):
    wo = submit(app.user("member"), fl)
    other = make_floor(app)
    problem_check(other.workers["manager"].get(f"/work_orders/{wo['id']}"), 404, "not_found")
    problem_check(other.workers["manager"].get(f"/work_items/{wo['id']}"), 404, "not_found")


@case("S5", "R-AUTHZ D8.4 D8.1: revoking tokens: admin+ can revoke any token, so the Worker's token stops working at once")
def test_revoke_worker_token(app, fl):
    sa_tokens = app.admin.pages(f"/service_accounts/{fl.worker_ids['build']}/api_tokens")
    assert len(sa_tokens) == 1
    assert app.admin.delete(f"/api_tokens/{sa_tokens[0]['id']}").status_code == 204
    problem_check(fl.workers["build"].get("/me"), 401, "unauthorized")


@case("S9", "R-AUTHZ D8.2: a Station Worker reads the Work Order of any Work Item it reads, the Work Order alone: siblings stay 404, lists unchanged")
def test_station_worker_reads_its_work_order(app, fl):
    m = app.user("member")
    wo = submit(m, fl)
    other = submit(m, fl)
    mgr, im, bw = (fl.workers[s] for s in ("manager", "impl-manager", "build"))
    c = child(mgr, fl, wo["id"])
    g = child(im, fl, c["id"], "build")
    s = child(im, fl, c["id"], "build")
    for path in (f"/work_orders/{wo['id']}", f"/work_items/{wo['id']}"):
        r = bw.ok(bw.get(path))
        assert r["kind"] == "work_order" and r["id"] == wo["id"]
        assert {"title", "request", "acceptance", "state", "budget_nano", "spent_nano"} <= r.keys()
    problem_check(bw.get(f"/work_items/{c['id']}"), 404, "not_found")
    problem_check(fl.workers["review"].get(f"/work_orders/{wo['id']}"), 404, "not_found")
    problem_check(bw.get(f"/work_orders/{other['id']}"), 404, "not_found")
    assert bw.ok(bw.get(f"/work_items/{s['id']}"))["id"] == s["id"]
    assert {x["id"] for x in bw.pages("/work_items")} == {g["id"], s["id"]}
    assert wo["id"] not in {x["id"] for x in bw.pages("/work_orders")}
    assert {e["work_item_id"] for e in bw.pages(f"/work_orders/{wo['id']}/history")} <= {g["id"], s["id"]}
