"""Work Items: state machine, Spend and Budget, load, verifying, texts, nanodollars (domain §1.12-1.17, §3-§6, §10)."""
import threading
import uuid

import pytest

from support.client import Rest, field_error, problem_check
from support.marks import case
from support.world import child, commit, make_floor, submit

B = "1000000000"


def events(a, wo_id, **kw):
    return a.pages(f"/work_orders/{wo_id}/history", **kw)


def kinds(a, wo_id):
    return [e["kind"] for e in events(a, wo_id)]


@pytest.fixture
def fl(app):
    return make_floor(app)


@case("S6", "D3.1 T1: submit puts the Work Order in_handoff on the top Root Station, attempt 1, spent 0, current station = supplier; History `submitted`; its commit puts it in_work")
def test_t1_submit(app, fl, member):
    wo = submit(member, fl, outcome_id=None, due_on="2030-01-31", handoff=True)
    assert wo["kind"] == "work_order" and wo["state"] == "in_handoff" and wo["attempt"] == 1
    assert wo["supplying_station_id"] == fl.stations["manager"] == wo["current_station_id"]
    assert wo["spent_nano"] == "0" and wo["own_spend_nano"] == "0" and wo["budget_nano"] == B
    assert wo["parent_id"] is None and wo["work_order_id"] == wo["id"] and wo["due_on"] == "2030-01-31"
    ev = events(app.admin, wo["id"])
    assert [e["kind"] for e in ev] == ["submitted"] and ev[0]["to_state"] == "in_handoff" and ev[0]["from_state"] is None
    assert ev[0]["actor_kind"] == "user" and ev[0]["target_floor_revision_id"] == fl.rev_id and ev[0]["detail"]["budget_nano"] == B
    assert commit(fl, wo)["state"] == "in_work"


@case("S6", "D3.1 T2 D3.3: a Station Worker creates a child for a Station its Station Sends To; children in_work; current station is the supplier")
def test_t2_create_child(app, fl, member):
    wo = submit(member, fl)
    c = child(fl.workers["manager"], fl, wo["id"], "impl-manager")
    assert c["kind"] == "work_item" and c["state"] == "in_work" and c["parent_id"] == wo["id"] and c["work_order_id"] == wo["id"]
    assert c["customer_station_id"] == fl.stations["manager"] and c["supplying_station_id"] == fl.stations["impl-manager"]
    assert c["depth"] == 1 and member.ok(member.get(f"/work_orders/{wo['id']}"))["children_count"] == 1
    assert kinds(app.admin, wo["id"]) == ["submitted", "committed", "created", "committed"]


@case("S6", "D3.1 T2: creation is refused (409 invalid_state) when the parent's supplier does not Send To the station, or the parent is not in_work")
def test_t2_preconditions(app, fl, member):
    wo = submit(member, fl)
    w = fl.workers["manager"]
    for to in ("build", "research", "manager"):  # not directly sent to by the manager
        r = w.post("/work_items", {"parent_id": wo["id"], "supplying_station_id": fl.stations[to], "title": "t", "request": "r", "budget_nano": "5"})
        problem_check(r, 409, "invalid_state")
    c = child(w, fl, wo["id"])
    cw = fl.workers["impl-manager"]
    cw.ok(cw.post(f"/work_items/{c['id']}/return", {"result": "done"}))
    r = cw.post("/work_items", {"parent_id": c["id"], "supplying_station_id": fl.stations["build"], "title": "t", "request": "r", "budget_nano": "5"})
    problem_check(r, 409, "invalid_state")  # parent in_review


@case("S6", "D3.1 T4-T6 D3.4.5: return -> in_review (result), accept -> accepted, reject -> in_work attempt+1 with a Rejection; a repeated POST with the same Idempotency-Key replays the first response")
def test_return_accept_reject(app, fl, member):
    a, mgr, im = app.admin, fl.workers["manager"], fl.workers["impl-manager"]
    wo = submit(member, fl)
    c = child(mgr, fl, wo["id"])
    rk, rb = str(uuid.uuid4()), {"result": "first try", "attachments": [{"label": "pr", "url": "https://example.test/pr/1"}]}
    first = im.post(f"/work_items/{c['id']}/return", rb, key=rk)
    r = im.ok(first)
    assert r["state"] == "in_review" and r["result"] == "first try" and r["current_station_id"] == fl.stations["manager"]
    again = im.post(f"/work_items/{c['id']}/return", rb, key=rk)
    assert again.status_code == first.status_code and again.json() == r and again.headers["idempotent-replayed"] == "true"
    rej = mgr.ok(mgr.post(f"/work_items/{c['id']}/reject", {"reason": "needs tests"}))
    assert rej["state"] == "in_work" and rej["attempt"] == 2 and rej["current_station_id"] == fl.stations["impl-manager"]
    assert a.ok(a.get("/rejections", work_item_id=c["id"]))["data"][0]["reason"] == "needs tests"
    im.ok(im.post(f"/work_items/{c['id']}/return", {"result": "second try"}))
    acc = mgr.ok(mgr.post(f"/work_items/{c['id']}/accept", content=None))
    assert acc["state"] == "accepted"
    assert [e["kind"] for e in events(a, wo["id"])] == ["submitted", "committed", "created", "committed", "returned", "wanted_changed",
                                                        "rejected", "wanted_changed", "returned", "wanted_changed", "accepted", "wanted_changed"]
    assert a.ok(a.get(f"/work_items/{c['id']}"))["accepted_children_count"] == 0
    atts = a.pages("/attachments", work_item_id=c["id"])
    assert [(x["label"], x["attached_on"], x["attempt"]) for x in atts] == [("pr", "return", 1)]


@case("S6", "D3.1 R-ERR: return, accept and reject are POST only; PUT on an action path is 405 method_not_allowed")
def test_put_on_action_is_405(app, fl, member):
    mgr, im = fl.workers["manager"], fl.workers["impl-manager"]
    wo = submit(member, fl)
    c = child(mgr, fl, wo["id"])
    for who, verb, body in ((im, "return", {"result": "r"}), (mgr, "accept", {}), (mgr, "reject", {"reason": "x"})):
        r = who.put(f"/work_items/{c['id']}/{verb}", body)
        problem_check(r, 405, "method_not_allowed")
        assert "POST" in r.headers["allow"]
    assert app.admin.ok(app.admin.get(f"/work_items/{c['id']}"))["state"] == "in_work"


@case("S6", "D3.1: `accepted` has no way out; invalid transitions are 409 invalid_state and change nothing (return when not in_work, accept when not in_review, reject without a reason is 422)")
def test_invalid_transitions(app, fl, member):
    mgr, im = fl.workers["manager"], fl.workers["impl-manager"]
    wo = submit(member, fl)
    c = child(mgr, fl, wo["id"])
    problem_check(mgr.post(f"/work_items/{c['id']}/accept"), 409, "invalid_state")                 # in_work
    problem_check(mgr.post(f"/work_items/{c['id']}/reject", {"reason": "x"}), 409, "invalid_state")
    field_error(im.post(f"/work_items/{c['id']}/return", {"result": ""}), "/result", "required")
    im.ok(im.post(f"/work_items/{c['id']}/return", {"result": "r"}))
    problem_check(im.post(f"/work_items/{c['id']}/return", {"result": "again"}, key="new"), 409, "invalid_state")
    field_error(mgr.post(f"/work_items/{c['id']}/reject", {}), "/reason", "required")
    mgr.ok(mgr.post(f"/work_items/{c['id']}/accept"))
    for r in (mgr.post(f"/work_items/{c['id']}/accept"), mgr.post(f"/work_items/{c['id']}/reject", {"reason": "x"}), im.post(f"/work_items/{c['id']}/return", {"result": "r"})):
        problem_check(r, 409, "invalid_state")
    assert app.admin.ok(app.admin.get(f"/work_items/{c['id']}"))["state"] == "accepted"


@case("S6", "D3.1 T5/T6 D8.1: a User (member+) accepts or rejects the Work Order itself; viewer cannot")
def test_user_accepts_work_order(app, fl, member):
    wo = submit(member, fl)
    mgr = fl.workers["manager"]
    mgr.ok(mgr.post(f"/work_items/{wo['id']}/return", {"result": "all done"}))
    problem_check(app.user("viewer").post(f"/work_items/{wo['id']}/accept"), 403, "forbidden")
    r = member.ok(member.post(f"/work_items/{wo['id']}/reject", {"reason": "more"}))
    assert r["state"] == "in_work" and r["attempt"] == 2
    mgr.ok(mgr.post(f"/work_items/{wo['id']}/return", {"result": "ok now"}))
    assert member.ok(member.post(f"/work_items/{wo['id']}/accept"))["state"] == "accepted"


@case("S6", "D3.2 D3.1 T3: there is no Work Limit: every committed item is in_work at once, nothing is queued_for_work and no `started` event is written; load counts them")
def test_no_work_limit(app, fl, member):
    mgr, im, bw = fl.workers["manager"], fl.workers["impl-manager"], fl.workers["build"]
    wo = submit(member, fl)
    i = child(mgr, fl, wo["id"])
    c1, c2, c3 = (child(im, fl, i["id"], "build") for _ in range(3))
    assert (c1["state"], c2["state"], c3["state"]) == ("in_work", "in_work", "in_work")
    assert app.admin.ok(app.admin.get(f"/stations/{fl.stations['build']}"))["load"] == 3
    bw.ok(bw.post(f"/work_items/{c1['id']}/return", {"result": "r"}))
    st = lambda x: app.admin.ok(app.admin.get(f"/work_items/{x['id']}"))["state"]
    assert (st(c1), st(c2), st(c3)) == ("in_review", "in_work", "in_work")
    assert app.admin.ok(app.admin.get(f"/stations/{fl.stations['build']}"))["load"] == 2
    assert [e for e in events(app.admin, wo["id"]) if e["kind"] in ("started", "handoff_started")] == []


@case("S6", "D3.2 T6: reject puts the item back in_work and in its Station's load, whatever else the Station works on")
def test_reject_goes_back_in_work(app, fl, member):
    mgr, im, bw = fl.workers["manager"], fl.workers["impl-manager"], fl.workers["build"]
    wo = submit(member, fl)
    i = child(mgr, fl, wo["id"])
    c1, c2 = child(im, fl, i["id"], "build"), child(im, fl, i["id"], "build")
    assert c2["state"] == "in_work"
    bw.ok(bw.post(f"/work_items/{c1['id']}/return", {"result": "r"}))
    assert app.admin.ok(app.admin.get(f"/stations/{fl.stations['build']}"))["load"] == 1
    im.ok(im.post(f"/work_items/{c1['id']}/reject", {"reason": "redo"}))
    assert app.admin.ok(app.admin.get(f"/work_items/{c1['id']}"))["state"] == "in_work"
    assert app.admin.ok(app.admin.get(f"/stations/{fl.stations['build']}"))["load"] == 2


@case("S6", "D4.1 D4.2: a Spend Report adds to own_spend_nano and to spent_nano of the item and every ancestor, atomically; History `spend_reported`")
def test_spend_rollup(app, fl, member):
    mgr, im, bw = fl.workers["manager"], fl.workers["impl-manager"], fl.workers["build"]
    wo = submit(member, fl)
    i = child(mgr, fl, wo["id"])
    leaf = child(im, fl, i["id"], "build", budget="900000000")
    r = bw.ok(bw.post("/spend_reports", {"work_item_id": leaf["id"], "amount_nano": "42"}), 201)
    assert r["amount_nano"] == "42" and r["station_id"] == fl.stations["build"]
    bw.ok(bw.post("/spend_reports", {"work_item_id": leaf["id"], "amount_nano": 8}), 201)  # JSON integer accepted
    a = app.admin
    got = lambda x: a.ok(a.get(f"/work_items/{x['id']}"))
    assert (got(leaf)["own_spend_nano"], got(leaf)["spent_nano"]) == ("50", "50")
    assert (got(i)["own_spend_nano"], got(i)["spent_nano"]) == ("0", "50")
    assert a.ok(a.get(f"/work_orders/{wo['id']}"))["spent_nano"] == "50"
    ev = [e for e in events(a, wo["id"]) if e["kind"] == "spend_reported"]
    assert [e["detail"]["amount_nano"] for e in ev] == ["42", "8"] and ev[-1]["detail"]["spent_nano"] == "50"
    assert len(a.pages("/spend_reports", work_item_id=leaf["id"])) == 2


@case("S6", "D4.1 D3.4: a Spend Report charges once per Idempotency Key; spend is reported in every State, in_handoff included; amount must be > 0")
def test_spend_idempotent_handoff_zero(app, fl, member):
    mgr, im, bw = fl.workers["manager"], fl.workers["impl-manager"], fl.workers["build"]
    wo = submit(member, fl)
    i = child(mgr, fl, wo["id"])
    c1 = child(im, fl, i["id"], "build")
    c2 = child(im, fl, i["id"], "build", handoff=True)
    assert c2["state"] == "in_handoff"
    k = str(uuid.uuid4())
    for _ in range(3):
        assert bw.post("/spend_reports", {"work_item_id": c1["id"], "amount_nano": "10"}, key=k).status_code == 201
    assert app.admin.ok(app.admin.get(f"/work_items/{c1['id']}"))["spent_nano"] == "10"
    assert bw.post("/spend_reports", {"work_item_id": c2["id"], "amount_nano": "1"}).status_code == 201
    field_error(bw.post("/spend_reports", {"work_item_id": c1["id"], "amount_nano": "0"}), "/amount_nano", "out_of_range")
    field_error(bw.post("/spend_reports", {"work_item_id": c1["id"], "amount_nano": "-5"}), "/amount_nano")


@case("S6", "D4.2 D5: concurrent Spend Reports on one tree sum exactly, with no deadlock and no lost update")
def test_concurrent_spend_sums(app, fl, member):
    mgr, im, bw = fl.workers["manager"], fl.workers["impl-manager"], fl.workers["build"]
    wo = submit(member, fl, budget="9000000000000")
    i = child(mgr, fl, wo["id"], budget="9000000000000")
    leaves = [child(im, fl, i["id"], "build", budget="9000000000000") for _ in range(3)]
    codes = []

    def go(leaf):
        c = Rest(app.base, bw.token)
        for _ in range(10):
            codes.append(c.post("/spend_reports", {"work_item_id": leaf["id"], "amount_nano": "7"}).status_code)

    ts = [threading.Thread(target=go, args=(leaf,)) for leaf in leaves for _ in range(2)]
    [t.start() for t in ts]
    [t.join() for t in ts]
    assert set(codes) == {201}
    a = app.admin
    assert a.ok(a.get(f"/work_orders/{wo['id']}"))["spent_nano"] == str(7 * 60)
    assert a.ok(a.get(f"/work_items/{i['id']}"))["spent_nano"] == str(7 * 60)
    assert all(a.ok(a.get(f"/work_items/{x['id']}"))["own_spend_nano"] == str(7 * 20) for x in leaves)


@case("S6", "D4.3 T7/T8: spent >= budget pauses the item and every in_work ancestor over its own budget; a Budget increase resumes; paused items cannot return or create children but may report spend")
def test_pause_resume(app, fl, member):
    a, mgr, im, bw = app.admin, fl.workers["manager"], fl.workers["impl-manager"], fl.workers["build"]
    wo = submit(member, fl, budget="100")
    i = child(mgr, fl, wo["id"], budget="1000")
    leaf = child(im, fl, i["id"], "build", budget="50")
    bw.ok(bw.post("/spend_reports", {"work_item_id": leaf["id"], "amount_nano": "100"}), 201)
    get = lambda x: a.ok(a.get(f"/work_items/{x['id']}"))["state"]
    assert (get(leaf), get(i), get(wo)) == ("paused", "in_work", "paused")  # ancestor i has budget 1000 > 100
    ev = [e for e in events(a, wo["id"]) if e["kind"] == "paused"]
    assert {e["work_item_id"] for e in ev} == {leaf["id"], wo["id"]} and all(e["actor_kind"] == "system" for e in ev)
    problem_check(bw.post(f"/work_items/{leaf['id']}/return", {"result": "r"}), 409, "invalid_state")
    problem_check(mgr.post("/work_items", {"parent_id": wo["id"], "supplying_station_id": fl.stations["impl-manager"], "title": "t", "request": "r", "budget_nano": "5"}), 409, "invalid_state")
    assert bw.post("/spend_reports", {"work_item_id": leaf["id"], "amount_nano": "1"}).status_code == 201  # late reports are recorded
    im.ok(im.post(f"/work_items/{leaf['id']}/budget_changes", {"delta_nano": "1000"}))
    assert get(leaf) == "in_work" and get(wo) == "paused"
    member.ok(member.post(f"/work_items/{wo['id']}/budget_changes", {"delta_nano": "10000"}))
    assert get(wo) == "in_work"
    assert {"paused", "resumed"} <= set(kinds(a, wo["id"]))


@case("S6", "D4.3.1 D3.1: change Budget: positive or negative delta; result must stay > 0 (409); not allowed once accepted (409); History `budget_changed` with old/new")
def test_budget_changes(app, fl, member):
    a, mgr, im = app.admin, fl.workers["manager"], fl.workers["impl-manager"]
    wo = submit(member, fl, budget="100")
    c = child(mgr, fl, wo["id"], budget="100")
    assert member.ok(member.post(f"/work_items/{c['id']}/budget_changes", {"delta_nano": "-40"}))["budget_nano"] == "60"
    problem_check(mgr.post(f"/work_items/{c['id']}/budget_changes", {"delta_nano": "-60"}), 409, "invalid_state")
    ev = [e for e in events(a, wo["id"]) if e["kind"] == "budget_changed"][0]
    assert ev["detail"] == {"delta_nano": "-40", "old_nano": "100", "new_nano": "60"}
    im.ok(im.post(f"/work_items/{c['id']}/return", {"result": "r"}))
    mgr.ok(mgr.post(f"/work_items/{c['id']}/accept"))
    problem_check(mgr.post(f"/work_items/{c['id']}/budget_changes", {"delta_nano": "1"}), 409, "invalid_state")
    field_error(member.post(f"/work_items/{wo['id']}/budget_changes", {"delta_nano": "1.5"}), "/delta_nano")


@case("S6", "D1.17 D4.2: nanodollars: strings out; JSON integer in; fraction, exponent, float, out-of-int64 and overflowing sums refused, never wrapped")
def test_nano_rules(app, fl, member):
    for bad in ["42.0", "4.2e1", "1e3", "9223372036854775808", "-1", "0", "", "abc", 4.5, True, None]:
        r = member.post("/work_orders", {"floor_id": fl.id, "title": "t", "request": "r", "budget_nano": bad})
        assert r.status_code == 422, bad
    wo = member.post("/work_orders", content=b'{"floor_id":"%s","title":"t","request":"r","budget_nano":9223372036854775807}' % fl.id.encode(),
                     headers={"Content-Type": "application/json"})
    assert wo.status_code == 201 and wo.json()["budget_nano"] == "9223372036854775807"
    # integer literal beyond 2^53 survives exactly (no float round trip)
    exact = member.post("/work_orders", content=b'{"floor_id":"%s","title":"t","request":"r","budget_nano":9007199254740993}' % fl.id.encode(),
                        headers={"Content-Type": "application/json"})
    assert exact.json()["budget_nano"] == "9007199254740993"
    f2 = member.post("/work_orders", {"floor_id": fl.id, "title": "t", "request": "r", "budget_nano": "9223372036854775807"}).json()
    field_error(member.post(f"/work_items/{f2['id']}/budget_changes", {"delta_nano": "1"}), "/delta_nano", "out_of_range")
    assert member.ok(member.get(f"/work_orders/{f2['id']}"))["budget_nano"] == "9223372036854775807"


@case("S6", "D4.2 D1.17.5: a Spend Report whose sum would leave the 64-bit range is refused (overflow), spent unchanged")
def test_spend_overflow(app, fl, member):
    mgr = fl.workers["manager"]
    wo = submit(member, fl, budget="9223372036854775807")
    mgr.ok(mgr.post("/spend_reports", {"work_item_id": wo["id"], "amount_nano": "9223372036854775800"}), 201)
    r = mgr.post("/spend_reports", {"work_item_id": wo["id"], "amount_nano": "100"})
    assert r.status_code in (409, 422)
    assert app.admin.ok(app.admin.get(f"/work_orders/{wo['id']}"))["spent_nano"] == "9223372036854775800"


@case("S6", "D3.5 D1.12: verifies: only items of the same Work Order requested by the creating Station; a Work Order verifies nothing; state unchanged")
def test_verifies(app, fl, member):
    a, mgr, im = app.admin, fl.workers["manager"], fl.workers["impl-manager"]
    wo = submit(member, fl)
    c1 = child(mgr, fl, wo["id"], "impl-manager")
    other = submit(member, fl)
    ok = child(mgr, fl, wo["id"], "plan-manager", verifies_ids=[c1["id"]])
    assert ok["verifies_ids"] == [c1["id"]] and a.ok(a.get(f"/work_items/{c1['id']}"))["state"] == "in_work"
    other_c = child(mgr, fl, other["id"], "impl-manager")
    r = mgr.post("/work_items", {"parent_id": wo["id"], "supplying_station_id": fl.stations["plan-manager"], "title": "t", "request": "r", "budget_nano": "5", "verifies_ids": [other_c["id"]]})
    assert r.status_code in (409, 422)  # other Work Order
    sub = child(im, fl, c1["id"], "build")  # requested by impl-manager, not by manager
    r = mgr.post("/work_items", {"parent_id": wo["id"], "supplying_station_id": fl.stations["impl-manager"], "title": "t", "request": "r", "budget_nano": "5", "verifies_ids": [sub["id"]]})
    assert r.status_code in (409, 422)
    assert [x["id"] for x in a.pages("/work_items", verifies_id=c1["id"])] == [ok["id"]]
    r = member.post("/work_orders", {"floor_id": fl.id, "title": "t", "request": "r", "budget_nano": "5", "verifies_ids": [c1["id"]]})
    assert r.status_code == 422  # a Work Order verifies nothing


@case("S6", "D10 D1.12 D1.14: texts are never truncated and over-limit input names the field and limit (title 1000, request/acceptance/result/reason 100000, attachments <= 100, URL absolute http(s) <= 2048, label <= 200)")
def test_text_limits_work(app, fl, member):
    mgr, im = fl.workers["manager"], fl.workers["impl-manager"]
    base = {"floor_id": fl.id, "title": "t", "request": "r", "budget_nano": "5"}
    e = field_error(member.post("/work_orders", {**base, "title": "t" * 1001}), "/title", "too_long")
    assert e["limit"] == 1000
    field_error(member.post("/work_orders", {**base, "request": "r" * 100001}), "/request", "too_long")
    field_error(member.post("/work_orders", {**base, "acceptance": "a" * 100001}), "/acceptance", "too_long")
    big = member.ok(member.post("/work_orders", {**base, "title": "t" * 1000, "request": "😀" * 100000, "acceptance": "a" * 100000}), 201)
    assert big["request"] == "😀" * 100000 and len(big["title"]) == 1000
    c = child(mgr, fl, big["id"])
    field_error(im.post(f"/work_items/{c['id']}/return", {"result": "r" * 100001}), "/result", "too_long")
    field_error(im.post(f"/work_items/{c['id']}/return", {"result": "r", "attachments": [{"label": "l" * 201, "url": "https://e.test/x"}]}), "/attachments/0/label", "too_long")
    field_error(im.post(f"/work_items/{c['id']}/return", {"result": "r", "attachments": [{"label": "l", "url": "ftp://e.test/x"}]}), "/attachments/0/url")
    field_error(im.post(f"/work_items/{c['id']}/return", {"result": "r", "attachments": [{"label": "l", "url": "https://e.test/" + "u" * 2050}]}), "/attachments/0/url", "too_long")
    assert im.post(f"/work_items/{c['id']}/return", {"result": "r", "attachments": [{"label": "l", "url": "https://e.test/x"}] * 101}).status_code == 422
    ok = im.ok(im.post(f"/work_items/{c['id']}/return", {"result": "ü" * 100000, "attachments": [{"label": "l", "url": "https://e.test/x"}] * 100}))
    assert ok["result"] == "ü" * 100000 and len(app.admin.pages("/attachments", work_item_id=c["id"])) == 100
    mgr.ok(mgr.post(f"/work_items/{c['id']}/reject", {"reason": "r" * 100000}))
    field_error(mgr.post(f"/work_items/{c['id']}/reject", {"reason": "r" * 100001}, key="x"), "/reason", "too_long")


@case("S6", "D1.12 D5: title, request, acceptance, parent, verifies are fixed; Work Order fields customer/outcome/due_on change in any State with `work_order_changed` (old and new); null clears; floor/revision never change")
def test_work_order_fields(app, fl, member):
    a = app.admin
    o = member.ok(member.post("/outcomes", {"name": "O"}), 201)
    wo = submit(member, fl)
    mgr = fl.workers["manager"]
    mgr.ok(mgr.post(f"/work_items/{wo['id']}/return", {"result": "r"}))
    member.ok(member.post(f"/work_items/{wo['id']}/accept"))
    got = member.ok(member.patch(f"/work_orders/{wo['id']}", {"outcome_id": o["id"], "due_on": "2031-02-03"}))  # still allowed when accepted
    assert got["outcome_id"] == o["id"] and got["due_on"] == "2031-02-03"
    got = member.ok(member.patch(f"/work_orders/{wo['id']}", {"due_on": None}))
    assert got["due_on"] is None
    ev = [e for e in events(a, wo["id"]) if e["kind"] == "work_order_changed"]
    assert [(e["detail"]["field"], e["detail"]["old"], e["detail"]["new"]) for e in ev] == [("outcome_id", None, o["id"]), ("due_on", None, "2031-02-03"), ("due_on", "2031-02-03", None)]
    for f in ("title", "request", "acceptance", "floor_id", "floor_revision_id", "budget_nano"):
        assert member.patch(f"/work_orders/{wo['id']}", {f: "x"}).status_code == 422
    field_error(member.patch(f"/work_orders/{wo['id']}", {"outcome_id": str(uuid.uuid4())}), "/outcome_id", "invalid_reference")
    assert member.patch(f"/work_orders/{wo['id']}", {}).status_code == 422


@case("S6", "D1.12: lists: Work Orders newest first (created_at, id desc) with filters; work_items tree order is depth-first")
def test_lists_and_filters(app, fl, member):
    a, mgr, im = app.admin, fl.workers["manager"], fl.workers["impl-manager"]
    w1, w2 = submit(member, fl), submit(member, fl)
    got = [x["id"] for x in a.pages("/work_orders", floor_id=fl.id, limit=1)]
    assert got == [w2["id"], w1["id"]]
    assert [x["id"] for x in a.pages("/work_orders", floor_id=fl.id, state="accepted")] == []
    c1 = child(mgr, fl, w1["id"])
    g1 = child(im, fl, c1["id"], "build")
    c2 = child(mgr, fl, w1["id"], "plan-manager")
    tree = [x["id"] for x in a.pages("/work_items", work_order_id=w1["id"], order="tree")]
    assert tree == [w1["id"], c1["id"], g1["id"], c2["id"]]
    assert next(x for x in a.pages("/work_items", work_order_id=w1["id"]) if x["id"] == w1["id"])["kind"] == "work_order"
    assert {x["id"] for x in a.pages("/work_items", parent_id=w1["id"])} == {c1["id"], c2["id"]}


@case("S6", "D3.4 R-IDEM: every work write is idempotent: repeated submit/create/return/accept/reject/budget/spend with one key take effect once; different body 422")
def test_work_writes_idempotent(app, fl, member):
    a, mgr, im = app.admin, fl.workers["manager"], fl.workers["impl-manager"]
    k = str(uuid.uuid4())
    body = {"floor_id": fl.id, "title": "once", "request": "r", "budget_nano": "10"}
    r1, r2 = member.post("/work_orders", body, key=k), member.post("/work_orders", body, key=k)
    assert r1.json()["id"] == r2.json()["id"] and r2.headers["idempotent-replayed"] == "true"
    problem_check(member.post("/work_orders", {**body, "title": "other"}, key=k), 422, "idempotency_key_reused")
    assert len([x for x in a.pages("/work_orders", floor_id=fl.id) if x["title"] == "once"]) == 1
    wo = r1.json()
    ck = str(uuid.uuid4())
    cb = {"parent_id": wo["id"], "supplying_station_id": fl.stations["impl-manager"], "title": "c", "request": "r", "budget_nano": "5"}
    assert mgr.post("/work_items", cb, key=ck).json()["id"] == mgr.post("/work_items", cb, key=ck).json()["id"]
    c = commit(fl, a.pages("/work_items", parent_id=wo["id"])[0])
    rk = str(uuid.uuid4())
    assert im.post(f"/work_items/{c['id']}/return", {"result": "x"}, key=rk).status_code == 200
    assert im.post(f"/work_items/{c['id']}/return", {"result": "x"}, key=rk).status_code == 200  # replay, not 409
    ak = str(uuid.uuid4())
    assert mgr.post(f"/work_items/{c['id']}/accept", key=ak).status_code == 200
    assert mgr.post(f"/work_items/{c['id']}/accept", key=ak).status_code == 200
    assert kinds(a, wo["id"]).count("accepted") == 1 and kinds(a, wo["id"]).count("returned") == 1


@case("S6", "D3.4 D6: a retried write with a key can be replayed after a Matara restart and still changes nothing more")
def test_idempotent_across_restart(app, fl, member):
    k = str(uuid.uuid4())
    body = {"floor_id": fl.id, "title": "restart", "request": "r", "budget_nano": "10"}
    r1 = member.post("/work_orders", body, key=k)
    app.matara.restart()
    r2 = member.post("/work_orders", body, key=k)
    assert r1.json()["id"] == r2.json()["id"]
