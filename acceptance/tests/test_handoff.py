"""Handoff: a supplier commits to or pushes back on a Work Item before working on it, the customer amends (domain §3)."""
import json
import uuid

import httpx
import pytest

from support.client import field_error, problem_check
from support.marks import case
from support.streams import events_of, read_sse, recv_until, subscribe, ws_connect
from support.world import child, commit, make_floor, submit


@pytest.fixture
def fl(app):
    return make_floor(app)


def get(a, item):
    return a.ok(a.get(f"/work_items/{item['id']}"))


def history(a, wo, kind=None):
    ev = a.pages(f"/work_orders/{wo['id']}/history")
    return [e for e in ev if kind is None or e["kind"] == kind]


def push_back(w, item, reasons="Unclear", key=None):
    return w.post(f"/work_items/{item['id']}/push_back", {"reasons": reasons}, key=key)


def amend(r, item, reply="Clarified", **kw):
    return r.post(f"/work_items/{item['id']}/amend", {"reply": reply, **kw})


@case("S12", "R-HANDOFF D3.1 D6: submit puts every Work Order in_handoff at once (nothing queues, no limit on the Station); commit puts it in_work at once (History committed)")
def test_submit_in_handoff_and_commit(app, member):
    fl = make_floor(app)
    a, mgr = app.admin, fl.workers["manager"]
    st = a.ok(a.get(f"/stations/{fl.stations['manager']}"))
    assert "handoff_limit" not in st and "work_limit" not in st and st["handoff_load"] == 0
    w1 = submit(member, fl, handoff=True)
    assert w1["state"] == "in_handoff" and w1["commitment"] is None and w1["push_back_round"] == 0 and w1["handoff_rounds"] == 5
    assert w1["current_station_id"] == fl.stations["manager"]
    assert "queued_reason" not in history(a, w1)[0]["detail"]
    w2 = submit(member, fl, handoff=True)
    assert w2["state"] == "in_handoff"
    assert a.ok(a.get(f"/stations/{fl.stations['manager']}"))["handoff_load"] == 2
    assert mgr.post("/spend_reports", {"work_item_id": w1["id"], "amount_nano": "1"}).status_code == 201
    field_error(mgr.post(f"/work_items/{w1['id']}/commit", {"understanding": ""}), "/understanding", "required")
    k = str(uuid.uuid4())
    c1 = mgr.post(f"/work_items/{w1['id']}/commit", {"understanding": "I will do it"}, key=k)
    c2 = mgr.post(f"/work_items/{w1['id']}/commit", {"understanding": "I will do it"}, key=k)
    assert c1.status_code == c2.status_code == 200 and c1.json() == c2.json() and c2.headers["idempotent-replayed"] == "true"
    done = c1.json()
    assert done["state"] == "in_work" and done["commitment"] == "I will do it"
    ev = history(a, w1, "committed")
    assert len(ev) == 1 and ev[0]["actor_kind"] == "service_account" and ev[0]["actor_name"] == "manager"
    assert (ev[0]["from_state"], ev[0]["to_state"], ev[0]["detail"]["understanding"]) == ("in_handoff", "in_work", "I will do it")
    assert get(a, w2)["state"] == "in_handoff"
    assert history(a, w2, "handoff_started") == [] and history(a, w1, "started") == []
    st = a.ok(a.get(f"/stations/{fl.stations['manager']}"))
    assert (st["handoff_load"], st["load"]) == (1, 1)


@case("S12", "R-HANDOFF D3.2: commit puts the item in_work at once, however many items its Station already works on; load is a count")
def test_commit_never_queues(app, fl, member):
    a, im = app.admin, fl.workers["impl-manager"]
    wo = submit(member, fl)
    i = child(fl.workers["manager"], fl, wo["id"])
    b = [child(im, fl, i["id"], "build", handoff=True) for _ in range(3)]
    assert [commit(fl, x)["state"] for x in b] == ["in_work"] * 3
    for ev in history(a, wo, "committed"):
        assert ev["to_state"] == "in_work" and "queued_reason" not in ev["detail"] and "work_limit" not in ev["detail"]
    assert history(a, wo, "started") == []
    assert a.ok(a.get(f"/stations/{fl.stations['build']}"))["load"] == 3


@case("S12", "R-HANDOFF D3.1 D3.3 D6: the supplier pushes back with reasons (pushed_back, at the customer, still in its handoff_load); the customer amends, which changes fields and returns it in_handoff")
def test_push_back_and_amend_child(app, fl, member):
    a, mgr, im = app.admin, fl.workers["manager"], fl.workers["impl-manager"]
    wo = submit(member, fl)
    c = child(mgr, fl, wo["id"], handoff=True, acceptance="tests pass")
    field_error(push_back(im, c, ""), "/reasons", "required")
    pb = im.ok(push_back(im, c, "Which module?"))
    assert pb["state"] == "pushed_back" and pb["push_back_round"] == 1 and pb["current_station_id"] == fl.stations["manager"]
    assert a.ok(a.get(f"/stations/{fl.stations['impl-manager']}"))["handoff_load"] == 1
    ev = history(a, wo, "pushed_back")[0]
    assert ev["detail"] == {"reasons": "Which module?", "round": 1, "rounds": 5}
    assert ev["target_station_id"] == fl.stations["manager"] and (ev["from_state"], ev["to_state"]) == ("in_handoff", "pushed_back")
    problem_check(im.post(f"/work_items/{c['id']}/commit", {"understanding": "u"}), 409, "invalid_state")
    field_error(amend(mgr, c, ""), "/reply", "required")
    am = mgr.ok(amend(mgr, c, "The parser", title="Fix the parser", request="Fix it in parser.rs"))
    assert am["state"] == "in_handoff" and am["push_back_round"] == 1 and am["title"] == "Fix the parser" and am["acceptance"] == "tests pass"
    assert am["current_station_id"] == fl.stations["impl-manager"]
    ev = history(a, wo, "amended")[0]
    assert ev["detail"] == {"reply": "The parser", "rounds_reset": False,
                            "changes": {"title": {"old": "Sub", "new": "Fix the parser"}, "request": {"old": "Do part", "new": "Fix it in parser.rs"}}}
    assert ev["target_station_id"] == fl.stations["impl-manager"] and (ev["from_state"], ev["to_state"]) == ("pushed_back", "in_handoff")
    problem_check(amend(mgr, c), 409, "invalid_state")
    assert commit(fl, c)["state"] == "in_work"


@case("S12", "R-HANDOFF R-AUTHZ D8.2: only the supplier's Worker commits and pushes back; only the customer Station's Worker amends a child")
def test_handoff_authorization(app, fl, member):
    mgr, im, bw = fl.workers["manager"], fl.workers["impl-manager"], fl.workers["build"]
    wo = submit(member, fl)
    c = child(mgr, fl, wo["id"], handoff=True)
    for who in (mgr, member, app.admin):
        problem_check(who.post(f"/work_items/{c['id']}/commit", {"understanding": "u"}), 403, "forbidden")
        problem_check(push_back(who, c), 403, "forbidden")
    assert bw.post(f"/work_items/{c['id']}/commit", {"understanding": "u"}).status_code == 404
    im.ok(push_back(im, c))
    for who in (im, member, app.admin):
        problem_check(amend(who, c), 403, "forbidden")
    assert get(app.admin, c)["state"] == "pushed_back"


@case("S12", "R-HANDOFF D3.1 D8.1: a push back on a Work Order is answered by a member User (current station null meanwhile); a viewer or a Station Worker cannot")
def test_work_order_push_back_answered_by_user(app, fl, member):
    mgr = fl.workers["manager"]
    wo = submit(member, fl, handoff=True)
    pb = mgr.ok(push_back(mgr, wo, "What is the deadline?"))
    assert pb["state"] == "pushed_back" and pb["current_station_id"] is None
    assert member.ok(member.get(f"/work_orders/{wo['id']}"))["state"] == "pushed_back"
    problem_check(amend(app.user("viewer"), wo), 403, "forbidden")
    problem_check(amend(mgr, wo), 403, "forbidden")
    am = member.ok(amend(member, wo, "Friday", acceptance="Ready by Friday"))
    assert am["state"] == "in_handoff" and am["acceptance"] == "Ready by Friday"
    ev = history(app.admin, wo, "amended")[0]
    assert ev["actor_kind"] == "user" and ev["detail"]["changes"] == {"acceptance": {"old": None, "new": "Ready by Friday"}}
    assert commit(fl, wo)["state"] == "in_work"


@case("S12", "R-HANDOFF D2 D3.1: once the Revision's handoff_rounds push backs are used the supplier must commit (409 invalid_state)")
def test_rounds_used_up(app, member):
    fl = make_floor(app)
    a, mgr = app.admin, fl.workers["manager"]
    a.ok(a.patch(f"/floor_revisions/{fl.rev_id}", {"handoff_rounds": 2}))
    wo = submit(member, fl, handoff=True)
    assert wo["handoff_rounds"] == 2
    for n in (1, 2):
        assert mgr.ok(push_back(mgr, wo))["push_back_round"] == n
        member.ok(amend(member, wo))
    p = problem_check(push_back(mgr, wo), 409, "invalid_state")
    assert "commit" in p["detail"]
    assert history(a, wo, "pushed_back")[-1]["detail"] == {"reasons": "Unclear", "round": 2, "rounds": 2}
    assert commit(fl, wo)["state"] == "in_work"
    fl0 = make_floor(app)
    a.ok(a.patch(f"/floor_revisions/{fl0.rev_id}", {"handoff_rounds": 0}))
    w0 = submit(member, fl0, handoff=True)
    problem_check(push_back(fl0.workers["manager"], w0), 409, "invalid_state")


@case("S12", "R-HANDOFF D2.2: handoff_rounds (default 5, 0 or more) is changed by PATCH on an unfrozen Revision only (409 revision_frozen) and copied by a fork")
def test_revision_handoff_rounds(app, member):
    fl = make_floor(app, workers=False)
    a = app.admin
    assert a.ok(a.get(f"/floor_revisions/{fl.rev_id}"))["handoff_rounds"] == 5
    field_error(a.patch(f"/floor_revisions/{fl.rev_id}", {"handoff_rounds": -1}), "/handoff_rounds", "out_of_range")
    assert a.patch(f"/floor_revisions/{fl.rev_id}", {}).status_code == 422
    r = a.ok(a.patch(f"/floor_revisions/{fl.rev_id}", {"handoff_rounds": 3}))
    assert r["handoff_rounds"] == 3 and r["id"] == fl.rev_id and "stations" in r
    problem_check(member.patch(f"/floor_revisions/{fl.rev_id}", {"handoff_rounds": 4}), 403, "forbidden")
    fork = a.ok(a.post("/floor_revisions", {"from_revision_id": fl.rev_id}), 201)
    assert fork["handoff_rounds"] == 3
    submit(member, fl)
    problem_check(a.patch(f"/floor_revisions/{fl.rev_id}", {"handoff_rounds": 1}), 409, "revision_frozen")
    assert a.ok(a.get(f"/floor_revisions/{fl.rev_id}"))["handoff_rounds"] == 3


@case("S12", "R-HANDOFF D1 D10: a Station takes no handoff_limit and no work_limit (unknown fields are refused); handoff_load counts in_handoff and pushed_back")
def test_station_has_no_limits(app, fl, member):
    a, mgr = app.admin, fl.workers["manager"]
    sid = fl.stations["impl-manager"]
    for field in ("handoff_limit", "work_limit"):
        assert 400 <= a.post("/stations", {"name": "x", "group_id": fl.groups["impl"], field: 2}).status_code < 500, field
        assert 400 <= a.patch(f"/stations/{sid}", {field: 2}).status_code < 500, field
        assert field not in a.ok(a.get(f"/stations/{sid}"))
    wo = submit(member, fl)
    c = [child(mgr, fl, wo["id"], handoff=True) for _ in range(3)]
    fl.workers["impl-manager"].ok(push_back(fl.workers["impl-manager"], c[0]))
    assert [x["state"] for x in c] == ["in_handoff"] * 3
    assert a.ok(a.get(f"/stations/{sid}"))["handoff_load"] == 3


@case("S12", "R-HANDOFF D3.1 D3.2: amend after commit sends the item back to in_handoff with push_back_round 0 and no commitment; it leaves its Station's load")
def test_amend_after_commit(app, fl, member):
    a, mgr, im = app.admin, fl.workers["manager"], fl.workers["impl-manager"]
    wo = submit(member, fl)
    c1 = child(mgr, fl, wo["id"], handoff=True)
    im.ok(push_back(im, c1))
    mgr.ok(amend(mgr, c1))
    assert commit(fl, c1)["state"] == "in_work"
    c2 = child(mgr, fl, wo["id"])
    assert c2["state"] == "in_work"
    assert a.ok(a.get(f"/stations/{fl.stations['impl-manager']}"))["load"] == 2
    am = mgr.ok(amend(mgr, c1, "Scope changed", request="Do less"))
    assert am["state"] == "in_handoff" and am["push_back_round"] == 0 and am["commitment"] is None and am["request"] == "Do less"
    ev = history(a, wo, "amended")[-1]
    assert (ev["from_state"], ev["to_state"], ev["detail"]["rounds_reset"]) == ("in_work", "in_handoff", True)
    assert history(a, wo, "started") == []
    st = a.ok(a.get(f"/stations/{fl.stations['impl-manager']}"))
    assert (st["load"], st["handoff_load"]) == (1, 1)


@case("S12", "R-HANDOFF D3.1: amend is refused in_handoff without a push back and in_review")
def test_amend_refusals(app, fl, member):
    mgr, im = fl.workers["manager"], fl.workers["impl-manager"]
    wo = submit(member, fl)
    c1 = child(mgr, fl, wo["id"], handoff=True)
    problem_check(amend(mgr, c1), 409, "invalid_state")
    commit(fl, c1)
    im.ok(im.post(f"/work_items/{c1['id']}/return", {"result": "r"}))
    problem_check(amend(mgr, c1), 409, "invalid_state")


@case("S12", "R-HANDOFF D3.1 T2: children may be created while the parent is in_handoff, pushed_back or in_work, not while in_review")
def test_children_during_handoff(app, fl, member):
    mgr, im = fl.workers["manager"], fl.workers["impl-manager"]
    wo = submit(member, fl)
    p = child(mgr, fl, wo["id"], handoff=True)
    assert child(im, fl, p["id"], "build")["state"] == "in_work"
    im.ok(push_back(im, p))
    assert child(im, fl, p["id"], "build", handoff=True)["state"] == "in_handoff"
    mgr.ok(amend(mgr, p))
    assert commit(fl, p)["state"] == "in_work"
    assert child(im, fl, p["id"], "build")["state"] == "in_work"
    q = child(mgr, fl, wo["id"])
    im.ok(im.post(f"/work_items/{q['id']}/return", {"result": "r"}))
    body = {"parent_id": q["id"], "supplying_station_id": fl.stations["build"], "title": "t", "request": "r", "budget_nano": "5"}
    problem_check(im.post("/work_items", body), 409, "invalid_state")


@case("S12", "R-HANDOFF R-WS D9.2.3: the WebSocket command `amend` replies to a push back and gives the item as REST returns it")
async def test_ws_amend(app, fl, member):
    mgr = fl.workers["manager"]
    wo = submit(member, fl, handoff=True)
    mgr.ok(push_back(mgr, wo))
    ws = await ws_connect(app.base, token=member.token)
    m = {"type": "command", "id": "am1", "idempotency_key": str(uuid.uuid4()), "action": "amend"}
    await ws.send(json.dumps({**m, "reply": "x"}))
    _, err = await recv_until(ws, lambda x: x.get("id") == "am1")
    assert err["type"] == "error"
    await ws.send(json.dumps({**m, "id": "am2", "idempotency_key": str(uuid.uuid4()), "work_item_id": wo["id"], "reply": "Here", "title": "Clearer"}))
    _, res = await recv_until(ws, lambda x: x.get("id") == "am2")
    assert res["type"] == "result" and res["data"]["state"] == "in_handoff" and res["data"]["title"] == "Clearer"
    assert res["data"] == member.ok(member.get(f"/work_orders/{wo['id']}"))
    await ws.send(json.dumps({**m, "id": "am3", "idempotency_key": str(uuid.uuid4()), "work_item_id": wo["id"], "reply": "Again"}))
    _, err = await recv_until(ws, lambda x: x.get("id") == "am3")
    assert err["type"] == "error" and err["error"]["code"] == "invalid_state"
    await ws.close()
    ev = history(app.admin, wo, "amended")
    assert len(ev) == 1 and ev[0]["detail"]["reply"] == "Here"


@case("S12", "R-HANDOFF R-SSE D6 D9.1: the handoff History Events reach the SSE stream in seq order with their states")
def test_handoff_events_on_sse(app, member):
    fl = make_floor(app)
    mgr = fl.workers["manager"]
    w1 = submit(member, fl, handoff=True)
    w2 = submit(member, fl, handoff=True)
    mgr.ok(push_back(mgr, w1))
    member.ok(amend(member, w1))
    commit(fl, w1)
    member.ok(amend(member, w1, "Changed my mind"))
    want = [("submitted", None, "in_handoff"), ("pushed_back", "in_handoff", "pushed_back"), ("wanted_changed", None, None),
            ("amended", "pushed_back", "in_handoff"), ("wanted_changed", None, None),
            ("committed", "in_handoff", "in_work"), ("amended", "in_work", "in_handoff")]
    _, fr = read_sse(app.base, f"/rest/v1/work_orders/{w1['id']}/history/stream", app.admin.token, want=len(want))
    ev = [f["data"] for f in events_of(fr)]
    assert [(e["kind"], e["from_state"], e["to_state"]) for e in ev] == want
    _, fr = read_sse(app.base, f"/rest/v1/work_orders/{w2['id']}/history/stream", app.admin.token, want=1)
    assert [(f["data"]["kind"], f["data"]["to_state"]) for f in events_of(fr)] == [("submitted", "in_handoff")]


@case("S12", "R-HANDOFF R-DOCS: OpenAPI lists commitWorkItem, pushBackWorkItem, amendWorkItem and updateFloorRevision; the state filter takes the new States")
def test_openapi_and_state_filter(app, fl, member):
    doc = httpx.get(app.base + "/rest/v1/openapi.json").json()
    ops = {(p, m): o["operationId"] for p, ms in doc["paths"].items() for m, o in ms.items() if isinstance(o, dict) and "operationId" in o}
    assert ops[("/work_items/{id}/commit", "post")] == "commitWorkItem"
    assert ops[("/work_items/{id}/push_back", "post")] == "pushBackWorkItem"
    assert ops[("/work_items/{id}/amend", "post")] == "amendWorkItem"
    assert ops[("/floor_revisions/{id}", "patch")] == "updateFloorRevision"
    wo = submit(member, fl, handoff=True)
    a = app.admin
    assert [x["id"] for x in a.pages("/work_orders", floor_id=fl.id, state="in_handoff")] == [wo["id"]]
    assert a.pages("/work_orders", floor_id=fl.id, state="in_work") == []
    for gone in ("queued", "queued_for_work", "queued_for_handoff"):
        field_error(a.get("/work_orders", state=gone), "state")
