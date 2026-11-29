import asyncio
import json
import uuid

import httpx
import pytest

from support.client import field_error, problem_check
from support.marks import case
from support.streams import events_of, read_sse, recv_until, subscribe, ws_connect
from support.world import child, make_floor, submit

CONFIGURED = ("manager", "impl-manager", "build")


def profile(name, recommended, **kw):
    return {"name": name, "harness": "claude_code", "harness_settings": {}, "model": f"model-{name}", "effort": None,
            "when": f"when {name} fits", "cost_hint": None, "recommended": recommended, **kw}


PROFILES = {
    "manager": [profile("standard", True, effort="medium", cost_hint="about a dollar"), profile("deep", False, effort="high")],
    "impl-manager": [profile("fast", False), profile("careful", True)],
    "build": [],
}


def configure(fl):
    a = fl.admin
    for name in CONFIGURED:
        body = {"title": f"Title of {name}", "job": f"{name} does its job.", "prompt": f"Private prompt of {name}",
                "profiles": PROFILES[name]}
        a.ok(a.patch(f"/stations/{fl.stations[name]}", body))
    return fl


@pytest.fixture
def fl(app):
    return configure(make_floor(app))


def events(a, wo_id):
    return a.pages(f"/work_orders/{wo_id}/history")


def kinds(a, wo_id):
    return [e["kind"] for e in events(a, wo_id)]


def ask(w, item_id, text="Which way?", **kw):
    return w.post(f"/work_items/{item_id}/questions", {"text": text, **kw})


def answer(r, q_id, text="This way."):
    return r.patch(f"/questions/{q_id}", {"answer": text})


def cmd(action, **kw):
    return json.dumps({"type": "command", "id": "c-" + uuid.uuid4().hex[:6], "idempotency_key": str(uuid.uuid4()), "action": action, **kw})


@case("S9", "R-STATION D1.11 D8: a Station Worker reads its own Station's prompt only; other Stations show title, job and profiles without prompt; Users who read the Floor see every prompt")
def test_prompt_visibility(app, fl):
    w = fl.workers["impl-manager"]
    own = w.ok(w.get(f"/stations/{fl.stations['impl-manager']}"))
    assert own["prompt"] == "Private prompt of impl-manager" and own["profiles"] == PROFILES["impl-manager"]
    other = w.ok(w.get(f"/stations/{fl.stations['manager']}"))
    assert "prompt" not in other
    assert other["title"] == "Title of manager" and other["job"] == "manager does its job." and other["profiles"] == PROFILES["manager"]
    listed = {s["name"]: s for s in w.pages("/stations", floor_revision_id=fl.rev_id)}
    assert listed["impl-manager"]["prompt"] == "Private prompt of impl-manager"
    assert all("prompt" not in s for n, s in listed.items() if n != "impl-manager")
    tree = {s["name"]: s for s in w.ok(w.get(f"/floor_revisions/{fl.rev_id}"))["stations"]}
    assert tree["impl-manager"]["prompt"] == "Private prompt of impl-manager" and "prompt" not in tree["build"]
    for user in (app.user("viewer"), app.admin):
        seen = {s["name"]: s for s in user.ok(user.get(f"/floor_revisions/{fl.rev_id}"))["stations"]}
        for name in CONFIGURED:
            assert seen[name]["prompt"] == f"Private prompt of {name}"
        assert seen["review"]["prompt"] is None and seen["review"]["profiles"] == [] and seen["review"]["title"] is None


@case("S9", "R-STATION D10 D1.11: title 200, job 500, prompt 10000, profile fields limited; names are unique keys; a non-empty list has exactly one recommended profile")
def test_station_validation(app, fl):
    a, path = app.admin, f"/stations/{fl.stations['review']}"
    field_error(a.patch(path, {"title": "x" * 201}), "/title", "too_long")
    field_error(a.patch(path, {"job": "x" * 501}), "/job", "too_long")
    field_error(a.patch(path, {"prompt": "x" * 10001}), "/prompt", "too_long")
    assert a.ok(a.patch(path, {"prompt": "é" * 10000}))["prompt"] == "é" * 10000
    field_error(a.patch(path, {"profiles": [profile("a", False)]}), "/profiles", "invalid_format")
    field_error(a.patch(path, {"profiles": [profile("a", True), profile("b", True)]}), "/profiles", "invalid_format")
    field_error(a.patch(path, {"profiles": [profile("a", True), profile("a", False)]}), "/profiles/1/name", "invalid_format")
    field_error(a.patch(path, {"profiles": [profile("Bad Key", True)]}), "/profiles/0/name")
    r = a.patch(path, {"profiles": [profile("a", True, harness="h" * 65, model="", when="w" * 501, effort="e" * 33, cost_hint="c" * 201)]})
    for pointer, code in [("/profiles/0/harness", "too_long"), ("/profiles/0/model", "required"), ("/profiles/0/when", "too_long"),
                          ("/profiles/0/effort", "too_long"), ("/profiles/0/cost_hint", "too_long")]:
        field_error(r, pointer, code)
    field_error(a.patch(path, {"profiles": None}), "/profiles", "not_allowed")
    opaque = [profile("odd", True, harness="no-such-harness ✨", model="anything at all")]
    assert a.ok(a.patch(path, {"profiles": opaque}))["profiles"] == opaque
    assert a.ok(a.patch(path, {"profiles": []}))["profiles"] == []
    made = a.ok(a.post("/stations", {"name": "extra", "group_id": fl.groups["impl"], "title": "T", "job": "J", "prompt": "P",
                                      "profiles": [profile("only", True)]}), 201)
    assert (made["title"], made["job"], made["prompt"], made["profiles"]) == ("T", "J", "P", [profile("only", True)])


@case("S9", "R-STATION D2.2: title, job, prompt and profiles live on the Floor Revision: frozen on submission, copied by a fork")
def test_freeze_and_fork(app, fl, member):
    a = app.admin
    submit(member, fl)
    problem_check(a.patch(f"/stations/{fl.stations['manager']}", {"prompt": "changed"}), 409, "revision_frozen")
    problem_check(a.patch(f"/stations/{fl.stations['manager']}", {"profiles": []}), 409, "revision_frozen")
    fork = a.ok(a.post("/floor_revisions", {"from_revision_id": fl.rev_id}), 201)
    by = {s["name"]: s for s in fork["stations"]}
    for name in CONFIGURED:
        assert by[name]["id"] != fl.stations[name]
        assert (by[name]["title"], by[name]["job"], by[name]["prompt"], by[name]["profiles"]) == (
            f"Title of {name}", f"{name} does its job.", f"Private prompt of {name}", PROFILES[name])
    assert a.ok(a.patch(f"/stations/{by['manager']['id']}", {"prompt": "fork only"}))["prompt"] == "fork only"
    assert a.ok(a.get(f"/stations/{fl.stations['manager']}"))["prompt"] == "Private prompt of manager"


@case("S9", "R-PROFILE D3.1 T1 T2: an item may name a profile of its supplier; without one the recommended profile is used; without profiles none; an unknown name is 422")
def test_profile_default(app, fl, member):
    wo = submit(member, fl)
    assert wo["profile"] == "standard"
    assert submit(member, fl, profile="deep")["profile"] == "deep"
    r = member.post("/work_orders", {"floor_id": fl.id, "title": "t", "request": "r", "budget_nano": "1", "profile": "nope"})
    field_error(r, "/profile", "invalid_reference")
    mgr = fl.workers["manager"]
    assert child(mgr, fl, wo["id"])["profile"] == "careful"
    assert child(mgr, fl, wo["id"], profile="fast")["profile"] == "fast"
    r = mgr.post("/work_items", {"parent_id": wo["id"], "supplying_station_id": fl.stations["impl-manager"], "title": "t",
                                 "request": "r", "budget_nano": "1", "profile": "standard"})
    field_error(r, "/profile", "invalid_reference")
    imp = child(mgr, fl, wo["id"])
    assert child(fl.workers["impl-manager"], fl, imp["id"], to="build")["profile"] is None
    ev = events(app.admin, wo["id"])
    assert next(e for e in ev if e["kind"] == "submitted")["detail"]["profile"] == "standard"
    assert [e["detail"]["profile"] for e in ev if e["kind"] == "created"][:2] == ["careful", "fast"]


@case("S9", "R-PROFILE D6 D8: only the customer changes an item's profile, while it is not accepted; the change is a profile_changed History Event")
def test_profile_change(app, fl, member):
    wo = submit(member, fl)
    path = f"/work_items/{wo['id']}"
    assert member.ok(member.patch(path, {"profile": "deep"}))["profile"] == "deep"
    field_error(member.patch(path, {"profile": "nope"}), "/profile", "invalid_reference")
    field_error(member.patch(path, {"profile": None}), "/profile")
    problem_check(app.user("viewer").patch(path, {"profile": "standard"}), 403, "forbidden")
    problem_check(fl.workers["manager"].patch(path, {"profile": "standard"}), 403, "forbidden")
    mgr = fl.workers["manager"]
    c = child(mgr, fl, wo["id"])
    cpath = f"/work_items/{c['id']}"
    problem_check(fl.workers["impl-manager"].patch(cpath, {"profile": "fast"}), 403, "forbidden")
    assert mgr.ok(mgr.patch(cpath, {"profile": "fast"}))["profile"] == "fast"
    fl.workers["impl-manager"].ok(fl.workers["impl-manager"].post(f"{cpath}/return", {"result": "r"}))
    mgr.ok(mgr.post(f"{cpath}/accept"))
    problem_check(mgr.patch(cpath, {"profile": "careful"}, key="after-accept"), 409, "invalid_state")
    changed = [e for e in events(app.admin, wo["id"]) if e["kind"] == "profile_changed"]
    assert [(e["detail"]["old"], e["detail"]["new"]) for e in changed] == [("standard", "deep"), ("careful", "fast")]


@case("S9", "R-QUESTION D8: the supplier asks its customer, the customer Station asks the supplier of its child; readers of the item read Questions; only the Actor asked answers, once")
def test_question_rights(app, fl, member):
    a, mgr, im, build = app.admin, fl.workers["manager"], fl.workers["impl-manager"], fl.workers["build"]
    wo = submit(member, fl)
    up = mgr.ok(ask(mgr, wo["id"], wait=True), 201)
    assert up["asked_by"]["kind"] == "station" and up["asked_by"]["id"] == fl.stations["manager"]
    assert up["asked_to"] == {"kind": "user", "id": member.user["id"], "name": member.user["name"]}
    assert up["state"] == "open" and up["wait"] is True and up["answer"] is None
    problem_check(ask(member, wo["id"]), 403, "forbidden")
    problem_check(ask(a, wo["id"]), 403, "forbidden")
    problem_check(ask(im, wo["id"]), 404)
    c = child(mgr, fl, wo["id"])
    down = mgr.ok(ask(mgr, c["id"], "What do you need?"), 201)
    assert down["asked_to"]["kind"] == "station" and down["asked_to"]["id"] == fl.stations["impl-manager"]
    side = im.ok(ask(im, c["id"], "Which branch?"), 201)
    assert side["asked_to"]["id"] == fl.stations["manager"]
    problem_check(ask(build, c["id"]), 404)
    field_error(ask(mgr, wo["id"], ""), "/text", "required")
    field_error(ask(mgr, wo["id"], "x" * 20001), "/text", "too_long")
    viewer = app.user("viewer")
    assert [q["id"] for q in viewer.pages(f"/work_items/{wo['id']}/questions")] == [up["id"]]
    assert viewer.ok(viewer.get(f"/questions/{side['id']}"))["text"] == "Which branch?"
    assert [q["id"] for q in im.pages(f"/work_items/{c['id']}/questions")] == [down["id"], side["id"]]
    problem_check(build.get(f"/questions/{down['id']}"), 404)
    problem_check(answer(mgr, down["id"]), 403, "forbidden")
    problem_check(answer(a, up["id"]), 403, "forbidden")
    problem_check(answer(viewer, up["id"]), 403, "forbidden")
    field_error(answer(member, up["id"], ""), "/answer", "required")
    got = member.ok(answer(member, up["id"], "Go ahead."))
    assert got["state"] == "answered" and got["answer"] == "Go ahead." and got["answered_by"]["id"] == member.user["id"] and got["answered_at"]
    problem_check(answer(member, up["id"], "again"), 409, "invalid_state")
    assert im.ok(answer(im, down["id"]))["answered_by"]["kind"] == "station"
    assert mgr.ok(answer(mgr, side["id"]))["state"] == "answered"
    assert [q["id"] for q in a.pages(f"/work_items/{c['id']}/questions", state="answered")] == [down["id"], side["id"]]
    field_error(a.get(f"/work_items/{c['id']}/questions", state="nope"), "state")


@case("S9", "R-QUESTION D8: a Station forwards a Question it was asked to its own customer with regarding")
def test_question_forwarding(app, fl, member):
    mgr, im = fl.workers["manager"], fl.workers["impl-manager"]
    wo = submit(member, fl)
    c = child(mgr, fl, wo["id"])
    q = im.ok(ask(im, c["id"], "Which database?"), 201)
    fwd = mgr.ok(ask(mgr, wo["id"], "Which database?", regarding_id=q["id"]), 201)
    assert fwd["regarding_id"] == q["id"] and fwd["asked_to"]["kind"] == "user"
    field_error(ask(mgr, c["id"], "down", regarding_id=q["id"]), "/regarding_id", "not_allowed")
    field_error(ask(mgr, wo["id"], "x", regarding_id=str(uuid.uuid4())), "/regarding_id", "invalid_reference")
    member.ok(answer(member, fwd["id"], "Postgres."))
    mgr.ok(answer(mgr, q["id"], "Postgres."))
    problem_check(ask(mgr, wo["id"], "again", regarding_id=q["id"]), 409, "invalid_state")


@case("S9", "R-QUESTION D3.1 D6: Questions still open close unanswered when their item is accepted (question_closed); no Question is asked about an accepted item")
def test_question_closes_on_accept(app, fl, member):
    mgr, im = fl.workers["manager"], fl.workers["impl-manager"]
    wo = submit(member, fl)
    c = child(mgr, fl, wo["id"])
    q1 = im.ok(ask(im, c["id"], "one"), 201)
    q2 = im.ok(ask(im, c["id"], "two"), 201)
    done = mgr.ok(ask(mgr, c["id"], "three"), 201)
    im.ok(answer(im, done["id"]))
    im.ok(im.post(f"/work_items/{c['id']}/return", {"result": "r"}))
    mgr.ok(mgr.post(f"/work_items/{c['id']}/accept"))
    states = {q["id"]: q for q in app.admin.pages(f"/work_items/{c['id']}/questions")}
    assert states[q1["id"]]["state"] == states[q2["id"]]["state"] == "closed" and states[q1["id"]]["answer"] is None
    assert states[q1["id"]]["closed_at"] and states[done["id"]]["state"] == "answered"
    closed = [e for e in events(app.admin, wo["id"]) if e["kind"] == "question_closed"]
    assert [e["detail"]["question_id"] for e in closed] == [q1["id"], q2["id"]]
    assert all(e["detail"]["reason"] == "accepted" and e["work_item_id"] == c["id"] for e in closed)
    problem_check(answer(mgr, q1["id"]), 409, "invalid_state")
    problem_check(ask(im, c["id"], "late"), 409, "invalid_state")


@case("S9", "R-QUESTION R-IDEM: asking and answering need an Idempotency Key and take effect once per key")
def test_question_idempotency(app, fl, member):
    mgr = fl.workers["manager"]
    wo = submit(member, fl)
    problem_check(mgr.post(f"/work_items/{wo['id']}/questions", {"text": "q"}, key=False), 400, "idempotency_key_required")
    first = mgr.ok(mgr.post(f"/work_items/{wo['id']}/questions", {"text": "q"}, key="ask-1"), 201)
    again = mgr.ok(mgr.post(f"/work_items/{wo['id']}/questions", {"text": "q"}, key="ask-1"), 201)
    assert first["id"] == again["id"] and len(app.admin.pages(f"/work_items/{wo['id']}/questions")) == 1
    problem_check(mgr.post(f"/work_items/{wo['id']}/questions", {"text": "other"}, key="ask-1"), 422, "idempotency_key_reused")
    problem_check(member.patch(f"/questions/{first['id']}", {"answer": "a"}, key=False), 400, "idempotency_key_required")
    member.ok(member.patch(f"/questions/{first['id']}", {"answer": "a"}, key="ans-1"))
    assert member.ok(member.patch(f"/questions/{first['id']}", {"answer": "a"}, key="ans-1"))["answer"] == "a"
    assert kinds(app.admin, wo["id"]).count("question_answered") == 1


@case("S9", "R-QUESTION R-SSE R-WS D6 D9: profile_changed, question_asked, question_answered and question_closed reach SSE and the WebSocket; answer_question is a WebSocket command")
async def test_question_events_on_streams(app, fl, member):
    mgr, im = fl.workers["manager"], fl.workers["impl-manager"]
    wo = submit(member, fl)
    watch = await ws_connect(app.base, token=app.admin.token)
    _, sub = await subscribe(watch, wo["id"])
    assert sub["type"] == "subscribed"
    member.ok(member.patch(f"/work_items/{wo['id']}", {"profile": "deep"}))
    c = child(mgr, fl, wo["id"])
    q = im.ok(ask(im, c["id"], "Which?"), 201)
    open_q = im.ok(ask(im, c["id"], "Left open"), 201)
    cmd_ws = await ws_connect(app.base, token=mgr.token)
    bad = cmd("answer_question", answer="x")
    await cmd_ws.send(bad)
    _, err = await recv_until(cmd_ws, lambda m: m.get("id") == json.loads(bad)["id"])
    assert err["type"] == "error" and err["error"]["code"] == "invalid_field"
    good = cmd("answer_question", question_id=q["id"], answer="That one.")
    await cmd_ws.send(good)
    _, res = await recv_until(cmd_ws, lambda m: m.get("id") == json.loads(good)["id"])
    assert res["type"] == "result" and res["data"]["state"] == "answered" and res["data"]["answer"] == "That one."
    await cmd_ws.close()
    im.ok(im.post(f"/work_items/{c['id']}/return", {"result": "r"}))
    mgr.ok(mgr.post(f"/work_items/{c['id']}/accept"))
    want = ["profile_changed", "question_asked", "question_asked", "question_answered", "question_closed"]
    seen = []
    while not all(k in seen for k in want) or seen.count("question_asked") < 2:
        _, m = await recv_until(watch, lambda m: m["type"] == "history_event", timeout=8)
        seen.append(m["event"]["kind"])
    await watch.close()
    assert [k for k in seen if k in want] == want
    _, frames = read_sse(app.base, f"/rest/v1/work_orders/{wo['id']}/history/stream", app.admin.token, timeout=3)
    by_kind = {}
    for f in events_of(frames):
        by_kind.setdefault(f["data"]["kind"], []).append(f["data"])
    assert by_kind["profile_changed"][0]["detail"] == {"old": "standard", "new": "deep"}
    assert [e["detail"]["question_id"] for e in by_kind["question_asked"]] == [q["id"], open_q["id"]]
    assert by_kind["question_answered"][0]["detail"] == {"question_id": q["id"], "answer": "That one."}
    assert by_kind["question_closed"][0]["detail"]["question_id"] == open_q["id"]
    r, _ = read_sse(app.base, f"/rest/v1/work_orders/{wo['id']}/history/stream", fl.workers["build"].token, timeout=1)
    assert r.status_code == 404


@case("S9", "R-DOCS R-QUESTION: OpenAPI documents the Question and profile operations; AsyncAPI documents answer_question")
def test_docs_cover_questions(app):
    doc = httpx.get(app.base + "/rest/v1/openapi.json").json()
    ops = {o["operationId"] for p in doc["paths"].values() for o in p.values() if isinstance(o, dict) and "operationId" in o}
    assert {"listQuestions", "askQuestion", "getQuestion", "answerQuestion", "changeWorkItem"} <= ops
    station = doc["components"]["schemas"]["StationOut"]["properties"]
    assert {"title", "job", "prompt", "profiles"} <= set(station)
    assert "answer_question" in str(httpx.get(app.base + "/websocket/v1/asyncapi.json").json())
