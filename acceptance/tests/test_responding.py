"""Whether runners respond (ADR-0026): the Floor's floor-services' one heartbeat, listing the runners it heard, and Matara's
own finding that a runner went silent: recorded on the Work Item and in History, a new run asked for with
`wanted.run`, the item held after 3 in a row, and nobody judged while the Floor's floor-services is silent.

MATARA_RUNNER_SILENT_AFTER is 3 s here, so a new run has 6 s, floor-services is down after 1 s and Matara sweeps
every 250 ms."""
import threading
import time
import uuid

from support.client import Rest, problem_check
from support.marks import case
from support.world import make_floor, submit

APP_ENV = {"MATARA_RUNNER_SILENT_AFTER": "3s"}


def infra(app, fl, purpose):
    a = app.admin
    sa = a.ok(a.post("/service_accounts", {"name": f"{purpose}-{uuid.uuid4().hex[:8]}", "role": "viewer"}), 201)
    a.ok(a.put(f"/service_accounts/{sa['id']}/floor_grants/{fl.id}", {"purpose": purpose}))
    scope = "runs:report" if purpose == "runs" else "stations:serve"
    tok = a.ok(a.post(f"/service_accounts/{sa['id']}/api_tokens", {"name": "t", "scopes": ["read", scope]}), 201)
    return Rest(app.base, tok["secret"], purpose)


def floor_beat(w, floor_id, runners=()):
    """floor-services' heartbeat, without an Idempotency-Key (R-IDEM: a heartbeat is a fact of now)."""
    return w.put(f"/floors/{floor_id}/heartbeat", {"runners": list(runners)}, key=False)


def heard(item_id, run=None):
    return {"work_item_id": item_id} if run is None else {"work_item_id": item_id, "run": run}


def item(app, item_id):
    return app.admin.ok(app.admin.get(f"/work_items/{item_id}"))


def kinds(app, wo_id, *k):
    return app.admin.pages(f"/work_orders/{wo_id}/history", kind=list(k))


class Beating:
    """floor-services' heartbeat every 300 ms, listing `runners` (a list of `heard` lines it may change), until
    stopped."""

    def __init__(self, serves, floor_id, runners=()):
        self.serves, self.floor_id, self.runners = serves, floor_id, list(runners)
        self.stop = threading.Event()
        self.t = threading.Thread(target=self.run, daemon=True)

    def run(self):
        while not self.stop.is_set():
            assert floor_beat(self.serves, self.floor_id, list(self.runners)).status_code == 204
            self.stop.wait(0.3)

    def __enter__(self):
        self.t.start()
        return self

    def __exit__(self, *exc):
        self.stop.set()
        self.t.join()


def until(f, within):
    end = time.monotonic() + within
    while time.monotonic() < end:
        v = f()
        if v:
            return v
        time.sleep(0.2)
    return f()


@case("S14", "R-RUN R-AUTHZ R-IDEM: only the account that serves the Floor sends its heartbeat, with no Idempotency-Key; it lists the runners it heard (204, no History); a listed item of another Floor, finished, or of an older run is ignored and the rest counts")
def test_heartbeats(app):
    fl, other = make_floor(app), make_floor(app)
    member = app.user("member")
    wo, theirs = submit(member, fl), submit(member, other)
    mgr = fl.workers["manager"]
    runs, serves = infra(app, fl, "runs"), infra(app, fl, "serves")
    assert wo["heard"] is None and wo["not_responding"] is None and wo["wanted"]["run"] == 0
    f = app.admin.ok(app.admin.get(f"/floors/{fl.id}"))
    assert f["floor_services"] == {"heard_at": None, "up_since": None, "down_since": None}

    n = len(app.admin.pages(f"/work_orders/{wo['id']}/history"))
    assert floor_beat(serves, fl.id, [heard(wo["id"])]).status_code == 204
    f = app.admin.ok(app.admin.get(f"/floors/{fl.id}"))["floor_services"]
    assert f["heard_at"] and f["up_since"] == f["heard_at"] and f["down_since"] is None
    assert item(app, wo["id"])["heard"]["run"] is None
    assert floor_beat(serves, fl.id, [heard(wo["id"], 0), heard(theirs["id"]), heard(str(uuid.uuid4()))]).status_code == 204
    h = item(app, wo["id"])["heard"]
    assert h["run"] == 0 and h["at"]
    assert item(app, theirs["id"])["heard"] is None, "an item of another Floor is ignored"
    assert len(app.admin.pages(f"/work_orders/{wo['id']}/history")) == n, "a heartbeat is not news"

    runs.ok(runs.put(f"/work_items/{wo['id']}/actual", {"value": "running", "run": 1}))
    assert floor_beat(serves, fl.id, [heard(wo["id"], 0)]).status_code == 204
    assert item(app, wo["id"])["heard"] == h, "an older run is ignored"
    assert floor_beat(serves, fl.id, [heard(wo["id"])]).status_code == 204
    assert item(app, wo["id"])["heard"]["at"] != h["at"], "a beat without a run counts whatever the run"

    assert floor_beat(serves, fl.id, [heard(wo["id"], 2**31), heard("x"), heard(wo["id"], 1)]).status_code == 204
    assert item(app, wo["id"])["heard"]["run"] == 1, "a bad line is skipped and the rest counts"
    for w in (runs, app.admin, mgr, member):
        problem_check(floor_beat(w, fl.id), 403, "forbidden")
    problem_check(floor_beat(serves, other.id), 403, "forbidden")
    problem_check(app.admin.put(f"/work_items/{wo['id']}/heartbeat", {}), 404, "not_found")


@case("S14", "R-RUN: Matara finds a runner it does not hear not responding, records it with a not_responding event, asks for a new run (wanted.run), and holds the item after 3 in a row until the customer retries; a runner it hears is left alone")
def test_a_silent_runner_gets_a_new_run_and_three_in_a_row_hold(app):
    fl = make_floor(app)
    member = app.user("member")
    silent, alive = submit(member, fl), submit(member, fl)
    runs, serves = infra(app, fl, "runs"), infra(app, fl, "serves")
    for wo in (silent, alive):
        runs.ok(runs.put(f"/work_items/{wo['id']}/actual", {"value": "running", "run": 1}))
    beating = Beating(serves, fl.id, [heard(alive["id"])])
    with beating:
        for n in (1, 2, 3):
            it = until(lambda: (i := item(app, silent["id"]))["wanted"]["run"] > n and i, within=12)
            assert it, f"silence {n} found"
            assert it["not_responding"]["run"] == n and it["not_responding"]["heard_at"] is None
            assert it["wanted"]["run"] == n + 1
            if n < 3:
                assert it["wanted"]["value"] == "running"
                runs.ok(runs.put(f"/work_items/{silent['id']}/actual", {"value": "running", "run": n + 1}))
            else:
                assert it["wanted"]["value"] == "idle" and it["wanted"]["reason"] == "held_not_responding"
                assert it["wanted"]["detail"] == "the runner did not respond 3 times in a row, each time for 3 s or more"
        ev = kinds(app, silent["id"], "not_responding")
        assert [e["detail"]["run"] for e in ev] == [1, 2, 3]
        assert ev[0]["actor_kind"] == "system" and ev[0]["detail"]["wanted_run"] == 2 and ev[0]["detail"]["silences"] == 1
        assert ev[-1]["target_station_id"] == fl.stations["manager"]
        last = kinds(app, silent["id"], "wanted_changed")[-1]
        assert last["detail"]["reason"] == "held_not_responding"

        a = item(app, alive["id"])
        assert a["not_responding"] is None and a["wanted"]["run"] == 0, "a runner Matara hears is never judged"

        member.ok(member.post(f"/work_items/{silent['id']}/retry", {}))
        it = item(app, silent["id"])
        assert it["wanted"]["value"] == "running" and it["wanted"]["reason"] is None
        runs.ok(runs.put(f"/work_items/{silent['id']}/actual", {"value": "running", "run": 4}))
        beating.runners.append(heard(silent["id"], 4))
        assert until(lambda: item(app, silent["id"])["not_responding"] is None, within=3), "a runner of a newer run is heard"


@case("S14", "R-RUN: while a Floor's floor-services is silent Matara records its link down and judges none of its runners; once it is heard again the runners get a fresh allowance")
def test_no_runner_is_judged_while_floor_services_is_silent(app):
    fl = make_floor(app)
    member = app.user("member")
    wo = submit(member, fl)
    runs, serves = infra(app, fl, "runs"), infra(app, fl, "serves")
    runs.ok(runs.put(f"/work_items/{wo['id']}/actual", {"value": "running", "run": 1}))
    # floor-services never heard: its link is recorded down, and the silent runner is not judged
    f = until(lambda: (x := app.admin.ok(app.admin.get(f"/floors/{fl.id}"))["floor_services"])["down_since"] and x, within=5)
    assert f and f["heard_at"] is None
    time.sleep(7)
    it = item(app, wo["id"])
    assert it["not_responding"] is None and it["wanted"]["run"] == 0
    # heard again: up from now; the runner, silent all along, is found only after its fresh allowance
    with Beating(serves, fl.id):
        time.sleep(0.5)
        f = app.admin.ok(app.admin.get(f"/floors/{fl.id}"))["floor_services"]
        assert f["down_since"] is None and f["up_since"]
        time.sleep(1.5)
        assert item(app, wo["id"])["not_responding"] is None, "within 3 s of the link coming back"
        it = until(lambda: (i := item(app, wo["id"]))["not_responding"] and i, within=6)
        assert it and it["wanted"]["run"] == 2
