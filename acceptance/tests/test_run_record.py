"""The run record of a Work Item (ADR-0022): `wanted`, worked out by Matara from the State and the Questions the
supplier waits on, and `actual`, reported by the supplying Station's Worker. Matara enforces neither."""
from support.client import field_error, problem_check
from support.marks import case
from support.world import child, make_floor, submit


def events(a, wo_id, *kinds):
    return a.pages(f"/work_orders/{wo_id}/history", **({"kind": list(kinds)} if kinds else {}))


def wanted(a, item_id):
    return a.ok(a.get(f"/work_items/{item_id}"))["wanted"]


def report(w, item_id, body, key=None):
    return w.put(f"/work_items/{item_id}/actual", body, key=key)


@case("S14", "R-RUN D3 D6: wanted is worked out by Matara from the State and an open Question the supplier waits on, each change a wanted_changed event right after what changed it")
def test_wanted_follows_the_flow(app):
    fl = make_floor(app)
    member = app.user("member")
    wo = submit(member, fl)
    mgr, imp = fl.workers["manager"], fl.workers["impl-manager"]
    assert wo["wanted"]["value"] == "running" and wo["wanted"]["question_id"] is None and wo["actual"] is None
    kid = child(mgr, fl, wo["id"])
    assert kid["state"] == "in_work" and kid["wanted"]["value"] == "running"
    assert events(app.admin, wo["id"], "wanted_changed") == [], "a new item starts running without an event"

    imp.ok(imp.post(f"/work_items/{kid['id']}/questions", {"text": "fyi", "wait": False}), 201)
    assert wanted(app.admin, kid["id"])["value"] == "running", "a Question not waited on changes nothing"
    q = imp.ok(imp.post(f"/work_items/{kid['id']}/questions", {"text": "which one?", "wait": True}), 201)
    w = wanted(app.admin, kid["id"])
    assert w == {"value": "idle", "question_id": q["id"], "reason": "question", "detail": None, "since": w["since"], "run": 0}
    ev = events(app.admin, wo["id"])
    assert [e["kind"] for e in ev[-2:]] == ["question_asked", "wanted_changed"]
    assert ev[-1]["work_item_id"] == kid["id"] and ev[-1]["actor_kind"] == "system" and ev[-1]["actor_name"] == "Matara"
    assert ev[-1]["target_station_id"] == fl.stations["impl-manager"]
    assert ev[-1]["detail"] == {"old": "running", "new": "idle", "question_id": q["id"], "old_reason": None,
                               "reason": "question", "reason_text": None}

    mgr.ok(mgr.patch(f"/questions/{q['id']}", {"answer": "the first"}))
    assert wanted(app.admin, kid["id"]) | {"since": None} == {"value": "running", "question_id": None, "reason": None, "detail": None,
                                                              "since": None, "run": 0}
    imp.ok(imp.post(f"/work_items/{kid['id']}/return", {"result": "done"}))
    assert wanted(app.admin, kid["id"])["value"] == "idle"
    mgr.ok(mgr.post(f"/work_items/{kid['id']}/reject", {"reason": "again"}))
    assert wanted(app.admin, kid["id"])["value"] == "running"
    imp.ok(imp.post(f"/work_items/{kid['id']}/return", {"result": "done"}))
    mgr.ok(mgr.post(f"/work_items/{kid['id']}/accept", {}))
    assert wanted(app.admin, kid["id"])["value"] == "stopped"
    changes = [(e["detail"]["old"], e["detail"]["new"]) for e in events(app.admin, wo["id"], "wanted_changed")]
    assert changes == [("running", "idle"), ("idle", "running"), ("running", "idle"), ("idle", "running"),
                       ("running", "idle"), ("idle", "stopped")]


@case("S14", "R-RUN D3 D4: pushed_back, amend, paused, resumed and cancel change wanted; a cancel changes it for every item it cancels")
def test_wanted_waits_with_the_customer_and_the_budget(app):
    fl = make_floor(app)
    member = app.user("member")
    wo = submit(member, fl)
    mgr, imp = fl.workers["manager"], fl.workers["impl-manager"]
    kid = child(mgr, fl, wo["id"], handoff=True)
    imp.ok(imp.post(f"/work_items/{kid['id']}/push_back", {"reasons": "unclear"}))
    assert wanted(app.admin, kid["id"])["value"] == "idle"
    mgr.ok(mgr.post(f"/work_items/{kid['id']}/amend", {"reply": "clearer"}))
    assert wanted(app.admin, kid["id"])["value"] == "running"
    imp.ok(imp.post(f"/work_items/{kid['id']}/commit", {"understanding": "ok"}))
    imp.ok(imp.post("/spend_reports", {"work_item_id": kid["id"], "amount_nano": "500000000"}), 201)
    kid = app.admin.ok(app.admin.get(f"/work_items/{kid['id']}"))
    assert kid["state"] == "paused" and kid["wanted"]["value"] == "idle"
    mgr.ok(mgr.post(f"/work_items/{kid['id']}/budget_changes", {"delta_nano": "1"}))
    assert wanted(app.admin, kid["id"])["value"] == "running"

    member.ok(member.post(f"/work_items/{wo['id']}/cancel", {}))
    for i in (wo["id"], kid["id"]):
        assert wanted(app.admin, i)["value"] == "stopped"
    stopped = {e["work_item_id"] for e in events(app.admin, wo["id"], "wanted_changed") if e["detail"]["new"] == "stopped"}
    assert stopped == {wo["id"], kid["id"]}


@case("S14", "R-RUN D6 D8: actual is reported by a Worker of the supplying Station in every State, waiting names what it waits for, each change an actual_changed event, the same report again a no-op")
def test_actual_is_reported_by_the_supplier(app):
    fl = make_floor(app)
    member = app.user("member")
    wo = submit(member, fl)
    mgr = fl.workers["manager"]
    item = mgr.ok(report(mgr, wo["id"], {"value": "waiting", "waiting_for": "worker", "reason": "no free worker"}))
    assert item["actual"] | {"since": None} == {"value": "waiting", "waiting_for": "worker", "reason": "no free worker", "since": None,
                                                 "crashes": 0, "run": 0}
    ev = events(app.admin, wo["id"])[-1]
    assert ev["kind"] == "actual_changed" and ev["actor_station_id"] == fl.stations["manager"]
    assert ev["detail"] == {"old": None, "new": "waiting", "waiting_for": "worker", "reason": "no free worker"}
    n = len(events(app.admin, wo["id"]))
    again = mgr.ok(report(mgr, wo["id"], {"value": "waiting", "waiting_for": "worker", "reason": "no free worker"}))
    assert again["actual"] == item["actual"] and len(events(app.admin, wo["id"])) == n
    item = mgr.ok(report(mgr, wo["id"], {"value": "running"}))
    assert item["actual"]["value"] == "running" and item["actual"]["waiting_for"] is None
    assert item["wanted"]["value"] == "running" and item["state"] == "in_work", "a report changes neither wanted nor the State"

    field_error(report(mgr, wo["id"], {"value": "waiting"}), "/waiting_for", "required")
    field_error(report(mgr, wo["id"], {"value": "idle", "waiting_for": "x"}), "/waiting_for", "not_allowed")
    field_error(report(mgr, wo["id"], {"value": "bogus"}), "/value", "invalid_format")
    field_error(report(mgr, wo["id"], {"value": "waiting", "waiting_for": "w" * 201}), "/waiting_for", "too_long")
    problem_check(report(member, wo["id"], {"value": "idle"}), 403, "forbidden")
    problem_check(report(app.admin, wo["id"], {"value": "idle"}), 403, "forbidden")
    problem_check(report(fl.add_worker("manager", scopes=("read",)), wo["id"], {"value": "idle"}), 403, "forbidden")
    problem_check(report(fl.workers["build"], wo["id"], {"value": "idle"}), 404, "not_found")

    member.ok(member.post(f"/work_items/{wo['id']}/cancel", {}))
    item = mgr.ok(report(mgr, wo["id"], {"value": "crashed", "reason": "out of memory"}))
    assert item["state"] == "cancelled" and item["wanted"]["value"] == "stopped" and item["actual"]["value"] == "crashed"
    kinds = [e["kind"] for e in events(app.admin, wo["id"], "wanted_changed", "actual_changed")]
    assert kinds == ["actual_changed", "actual_changed", "wanted_changed", "actual_changed"]


def session(w, item_id, body, key=None):
    return w.put(f"/work_items/{item_id}/session", body, key=key)


UNTIL = "2026-11-26T14:05:01Z"


@case("S14", "R-RUN D6 D8: the session is reported by a Worker of the supplying Station in every State, each status carries the fields it requires and refuses the others, each change a session_changed event, the same report again a no-op, and nobody else may report it")
def test_session_is_reported_by_the_supplier(app):
    fl = make_floor(app)
    member = app.user("member")
    wo = submit(member, fl)
    mgr = fl.workers["manager"]
    assert wo["session"] is None

    item = mgr.ok(session(mgr, wo["id"], {"status": "waiting", "waiting_for": "model_account", "until": UNTIL,
                                          "reason": "usage limit", "turn": 7, "run": 0}))
    assert item["session"] | {"since": None} == {"status": "waiting", "waiting_for": "model_account", "until": "2026-11-26T14:05:01.000000Z",
                                                 "reason": "usage limit", "retry": None, "retries": None, "turn": 7, "run": 0, "since": None}
    assert item["wanted"]["value"] == "running" and item["state"] == "in_work", "a report changes neither wanted nor the State"
    ev = events(app.admin, wo["id"])[-1]
    assert ev["kind"] == "session_changed" and ev["actor_station_id"] == fl.stations["manager"]
    assert ev["detail"] == {"old": None, "new": "waiting", "waiting_for": "model_account", "until": "2026-11-26T14:05:01.000000Z",
                            "reason": "usage limit", "retry": None, "retries": None, "turn": 7, "run": 0}
    n = len(events(app.admin, wo["id"]))
    again = mgr.ok(session(mgr, wo["id"], {"status": "waiting", "waiting_for": "model_account", "until": UNTIL,
                                           "reason": "usage limit", "turn": 7, "run": 0}))
    assert again["session"] == item["session"] and len(events(app.admin, wo["id"])) == n
    mgr.ok(session(mgr, wo["id"], {"status": "working", "turn": 8, "run": 0}))
    mgr.ok(session(mgr, wo["id"], {"status": "working", "turn": 9, "run": 0}))
    assert len(events(app.admin, wo["id"])) == n + 2, "working after working with another turn is a change"
    mgr.ok(session(mgr, wo["id"], {"status": "retrying", "until": UNTIL, "reason": "Internal error", "retry": 1, "retries": 2, "turn": 9, "run": 0}))
    mgr.ok(session(mgr, wo["id"], {"status": "idle", "run": 0}))
    item = mgr.ok(session(mgr, wo["id"], {"status": "gave_up", "reason": "turn 9 failed 3 times", "turn": 9, "run": 0}))
    assert item["session"]["status"] == "gave_up" and item["session"]["until"] is None

    for body, pointer, code in [
        ({"status": "bogus"}, "/status", "invalid_format"),
        ({"status": "working", "reason": "r"}, "/reason", "not_allowed"),
        ({"status": "working", "until": UNTIL}, "/until", "not_allowed"),
        ({"status": "idle", "waiting_for": "x"}, "/waiting_for", "not_allowed"),
        ({"status": "waiting"}, "/waiting_for", "required"),
        ({"status": "waiting", "waiting_for": "w" * 201}, "/waiting_for", "too_long"),
        ({"status": "waiting", "waiting_for": "x", "until": "tomorrow"}, "/until", "invalid_format"),
        ({"status": "retrying", "retry": 1, "retries": 2}, "/until", "required"),
        ({"status": "retrying", "until": UNTIL, "retries": 2}, "/retry", "required"),
        ({"status": "retrying", "until": UNTIL, "retry": 3, "retries": 2}, "/retries", "out_of_range"),
        ({"status": "idle", "retry": 1, "retries": 1}, "/retry", "not_allowed"),
        ({"status": "gave_up"}, "/reason", "required"),
        ({"status": "idle", "turn": 0}, "/turn", "out_of_range"),
    ]:
        field_error(session(mgr, wo["id"], body), pointer, code)
    assert session(mgr, wo["id"], {"status": "idle", "extra": 1}).status_code == 422
    assert member.ok(member.get(f"/work_items/{wo['id']}"))["session"]["status"] == "gave_up", "refused reports store nothing"

    problem_check(session(member, wo["id"], {"status": "idle"}), 403, "forbidden")
    problem_check(session(app.admin, wo["id"], {"status": "idle"}), 403, "forbidden")
    problem_check(session(fl.add_worker("manager", scopes=("read",)), wo["id"], {"status": "idle"}), 403, "forbidden")
    problem_check(session(fl.workers["build"], wo["id"], {"status": "idle"}), 404, "not_found")
    kid = child(mgr, fl, wo["id"])
    problem_check(session(mgr, kid["id"], {"status": "idle"}), 403, "forbidden")
    fl.workers["impl-manager"].ok(session(fl.workers["impl-manager"], kid["id"], {"status": "idle"}))

    member.ok(member.post(f"/work_items/{wo['id']}/cancel", {}))
    item = mgr.ok(session(mgr, wo["id"], {"status": "idle", "run": 0}))
    assert item["state"] == "cancelled" and item["session"]["status"] == "idle"
    assert len(events(app.admin, wo["id"], "session_changed")) == 8


@case("S14", "R-RUN D6: a session report for a run older than the item's actual.run is refused with 409 and stores nothing; the current run and a newer one are taken, none once a run is stored, and actual.run is never lowered")
def test_session_report_of_an_older_run_is_refused(app):
    fl = make_floor(app)
    wo = submit(app.user("member"), fl)
    mgr = fl.workers["manager"]
    mgr.ok(report(mgr, wo["id"], {"value": "running", "run": 2}))
    problem_check(session(mgr, wo["id"], {"status": "working", "turn": 1, "run": 1}), 409, "conflict")
    assert app.admin.ok(app.admin.get(f"/work_items/{wo['id']}"))["session"] is None
    assert mgr.ok(session(mgr, wo["id"], {"status": "working", "turn": 1, "run": 2}))["session"]["run"] == 2
    assert mgr.ok(session(mgr, wo["id"], {"status": "idle", "run": 3}))["session"]["run"] == 3
    problem_check(session(mgr, wo["id"], {"status": "idle"}), 409, "conflict")
    problem_check(report(mgr, wo["id"], {"value": "suspended", "run": 1}), 409, "conflict")
    assert app.admin.ok(app.admin.get(f"/work_items/{wo['id']}"))["actual"]["run"] == 2
    mgr.ok(report(mgr, wo["id"], {"value": "running", "run": 4}))
    problem_check(session(mgr, wo["id"], {"status": "idle", "run": 3}), 409, "conflict")
    mgr.ok(session(mgr, wo["id"], {"status": "idle", "run": 4}))


@case("S14", "R-RUN D6 D8: actual carries crashes and run, left as they were when not sent, and a report of the old value idle is stored and read as suspended")
def test_actual_crashes_run_and_the_old_idle(app):
    fl = make_floor(app)
    wo = submit(app.user("member"), fl)
    mgr = fl.workers["manager"]
    item = mgr.ok(report(mgr, wo["id"], {"value": "running"}))
    assert item["actual"]["crashes"] == 0 and item["actual"]["run"] == 0
    item = mgr.ok(report(mgr, wo["id"], {"value": "crashed", "reason": "oom", "crashes": 2, "run": 3}))
    assert item["actual"]["crashes"] == 2 and item["actual"]["run"] == 3
    assert events(app.admin, wo["id"])[-1]["detail"]["crashes"] == 2
    item = mgr.ok(report(mgr, wo["id"], {"value": "idle"}))
    assert item["actual"]["value"] == "suspended" and item["actual"]["crashes"] == 2 and item["actual"]["run"] == 3
    assert events(app.admin, wo["id"])[-1]["detail"]["new"] == "suspended"
    n = len(events(app.admin, wo["id"]))
    again = mgr.ok(report(mgr, wo["id"], {"value": "suspended", "crashes": 2, "run": 3}))
    assert again["actual"] == item["actual"] and len(events(app.admin, wo["id"])) == n
    field_error(report(mgr, wo["id"], {"value": "running", "crashes": -1}), "/crashes", "out_of_range")
    field_error(report(mgr, wo["id"], {"value": "running", "run": -1}), "/run", "out_of_range")


def retry(w, item_id, body=None, key=None):
    return w.post(f"/work_items/{item_id}/retry", body, key=key)


def gave_up(w, item_id, reason="turn 7 failed 3 times: Internal error", **kw):
    return w.ok(session(w, item_id, {"status": "gave_up", "reason": reason, "turn": 7, **kw}))


@case("S14", "R-RUN D6 D8: a session that gave up, or 3 crashes in a row, hold the item (wanted idle with the reason held_gave_up or held_crashes and why), and only retry, amend or cancel clear the hold, not an answered Question, a message, a later report or the Budget")
def test_a_hold_stays_until_an_explicit_act(app):
    fl = make_floor(app)
    wo = submit(app.user("member"), fl)
    mgr, imp = fl.workers["manager"], fl.workers["impl-manager"]
    kid = child(mgr, fl, wo["id"])
    item = gave_up(imp, kid["id"])
    assert item["wanted"] | {"since": None} == {"value": "idle", "question_id": None, "reason": "held_gave_up",
                                                 "detail": "turn 7 failed 3 times: Internal error", "since": None,
                                                 "run": 0}
    ev = events(app.admin, wo["id"])[-1]
    assert ev["kind"] == "wanted_changed" and ev["detail"]["reason"] == "held_gave_up"
    assert ev["detail"]["reason_text"] == "turn 7 failed 3 times: Internal error"

    q = imp.ok(imp.post(f"/work_items/{kid['id']}/questions", {"text": "which?", "wait": True}), 201)
    mgr.ok(mgr.patch(f"/questions/{q['id']}", {"answer": "that one"}))
    mgr.ok(mgr.post(f"/work_items/{kid['id']}/questions", {"text": "any news?", "wait": False}), 201)
    for body in [{"status": "working", "turn": 8, "run": 0}, {"status": "idle", "run": 0},
                 {"status": "gave_up", "reason": "again", "run": 0}]:
        imp.ok(session(imp, kid["id"], body))
        assert wanted(app.admin, kid["id"])["reason"] == "held_gave_up", body
    imp.ok(report(imp, kid["id"], {"value": "running", "run": 1}))
    imp.ok(session(imp, kid["id"], {"status": "working", "run": 1}))
    imp.ok(imp.post("/spend_reports", {"work_item_id": kid["id"], "amount_nano": "500000000"}), 201)
    assert app.admin.ok(app.admin.get(f"/work_items/{kid['id']}"))["state"] == "paused"
    mgr.ok(mgr.post(f"/work_items/{kid['id']}/budget_changes", {"delta_nano": "1"}))
    w = wanted(app.admin, kid["id"])
    assert w["value"] == "idle" and w["reason"] == "held_gave_up" and w["detail"] == "turn 7 failed 3 times: Internal error"
    assert events(app.admin, wo["id"], "retried") == []

    kid2 = child(mgr, fl, wo["id"])
    for n in (1, 2):
        imp.ok(report(imp, kid2["id"], {"value": "crashed", "reason": "oom", "crashes": n}))
        assert wanted(app.admin, kid2["id"])["value"] == "running"
    imp.ok(report(imp, kid2["id"], {"value": "crashed", "reason": "oom", "crashes": 3}))
    w = wanted(app.admin, kid2["id"])
    assert w["value"] == "idle" and w["reason"] == "held_crashes" and w["detail"] == "crashed 3 times in a row: oom"
    imp.ok(report(imp, kid2["id"], {"value": "running", "run": 1, "crashes": 0}))
    assert wanted(app.admin, kid2["id"])["reason"] == "held_crashes"

    kid3 = child(mgr, fl, wo["id"])
    gave_up(imp, kid3["id"])
    amended = mgr.ok(mgr.post(f"/work_items/{kid3['id']}/amend", {"reply": "smaller steps"}))
    assert amended["wanted"]["value"] == "running" and amended["wanted"]["reason"] is None
    kid4 = child(mgr, fl, wo["id"])
    gave_up(imp, kid4["id"])
    mgr.ok(mgr.post(f"/work_items/{kid4['id']}/cancel", {}))
    assert wanted(app.admin, kid4["id"])["value"] == "stopped"


@case("S14", "R-RUN D6 D8: retry clears a hold once, an old give-up cannot hold the item again, a new one does, and 3 crashes after a retry are needed to hold it again")
def test_retry_clears_a_hold_once(app):
    fl = make_floor(app)
    wo = submit(app.user("member"), fl)
    mgr, imp = fl.workers["manager"], fl.workers["impl-manager"]
    kid = child(mgr, fl, wo["id"])
    gave_up(imp, kid["id"])
    item = mgr.ok(retry(mgr, kid["id"], {"reason": "the account is back"}))
    assert item["wanted"]["value"] == "running" and item["wanted"]["reason"] is None and item["wanted"]["detail"] is None
    assert item["session"]["status"] == "gave_up"
    ev = events(app.admin, wo["id"])
    assert [e["kind"] for e in ev[-2:]] == ["retried", "wanted_changed"]
    assert ev[-2]["detail"]["held"] == "gave_up" and ev[-2]["detail"]["reason"] == "the account is back"
    assert ev[-2]["actor_kind"] == "service_account" and ev[-1]["detail"]["new"] == "running"
    problem_check(retry(mgr, kid["id"]), 409, "conflict")
    imp.ok(report(imp, kid["id"], {"value": "running", "run": 1}))
    imp.ok(report(imp, kid["id"], {"value": "stopped"}))
    assert wanted(app.admin, kid["id"])["value"] == "running", "an old give-up does not hold it again"
    item = imp.ok(session(imp, kid["id"], {"status": "gave_up", "reason": "boom", "turn": 9, "run": 1}))
    assert item["wanted"]["reason"] == "held_gave_up" and item["wanted"]["detail"] == "boom"
    mgr.ok(retry(mgr, kid["id"]))

    kid2 = child(mgr, fl, wo["id"])
    for n in (1, 2, 3):
        imp.ok(report(imp, kid2["id"], {"value": "crashed", "crashes": n}))
    assert wanted(app.admin, kid2["id"])["reason"] == "held_crashes"
    mgr.ok(retry(mgr, kid2["id"]))
    for n in (4, 5):
        imp.ok(report(imp, kid2["id"], {"value": "crashed", "crashes": n}))
        assert wanted(app.admin, kid2["id"])["value"] == "running"
    imp.ok(report(imp, kid2["id"], {"value": "crashed", "crashes": 6}))
    assert wanted(app.admin, kid2["id"])["reason"] == "held_crashes"


@case("S14", "R-RUN D6 D8: the customer of the item (its ordering Station's Worker, the customer user of a Work Order) and Owners may retry; nobody else; 409 when the item is not held or not in_handoff or in_work")
def test_who_may_retry(app):
    fl = make_floor(app)
    member, viewer = app.user("member"), app.user("viewer")
    wo = submit(member, fl)
    mgr, imp = fl.workers["manager"], fl.workers["impl-manager"]
    kid = child(mgr, fl, wo["id"])
    gave_up(imp, kid["id"])
    for who in (imp, fl.workers["build"], fl.add_worker("manager", scopes=("read",)), member, app.user("admin"), viewer):
        assert retry(who, kid["id"]).status_code in (403, 404)
    assert wanted(app.admin, kid["id"])["reason"] == "held_gave_up"
    assert app.admin.ok(retry(app.admin, kid["id"]))["wanted"]["value"] == "running", "an Owner may"

    gave_up(mgr, wo["id"], "gave up on the order")
    assert wanted(app.admin, wo["id"])["detail"] == "gave up on the order"
    for who in (mgr, viewer):
        assert retry(who, wo["id"]).status_code == 403
    assert member.ok(retry(member, wo["id"]))["wanted"]["value"] == "running"
    problem_check(retry(member, wo["id"]), 409, "conflict")

    kid2 = child(mgr, fl, wo["id"])
    gave_up(imp, kid2["id"])
    imp.ok(imp.post("/spend_reports", {"work_item_id": kid2["id"], "amount_nano": "500000000"}), 201)
    problem_check(retry(mgr, kid2["id"]), 409, "invalid_state")
    member.ok(member.post(f"/work_items/{wo['id']}/cancel", {}))
    problem_check(retry(mgr, kid2["id"]), 409, "invalid_state")
