"""History list and SSE stream (domain §6, §9.1, §9.3; SPEC §5.5, §6.1; ADR-0010)."""
import threading
import time
import uuid

import httpx
import pytest

from support.client import Rest, problem_check
from support.marks import case
from support.streams import events_of, read_sse
from support.world import child, make_floor, submit

APP_ENV = {"MATARA_SSE_HEARTBEAT_INTERVAL": "1s"}


@pytest.fixture
def fl(app):
    return make_floor(app)


def make_history(app, fl, member, n_children=3):
    wo = submit(member, fl)
    mgr, im = fl.workers["manager"], fl.workers["impl-manager"]
    cs = [child(mgr, fl, wo["id"]) for _ in range(n_children)]
    for c in cs:
        im.ok(im.post(f"/work_items/{c['id']}/return", {"result": "r"}))
    return wo, cs


@case("S7", "D6.1 D9.3: the paged History list is seq ascending by default; seq is strictly increasing; fields per §6.1; texts never shortened")
def test_history_list(app, fl, member):
    wo, cs = make_history(app, fl, member)
    ev = app.admin.pages(f"/work_orders/{wo['id']}/history", limit=2)
    assert [e["kind"] for e in ev] == ["submitted", "committed"] + ["created", "committed"] * 3 + ["returned", "wanted_changed"] * 3
    seqs = [e["seq"] for e in ev]
    assert seqs == sorted(set(seqs)) and all(isinstance(s, int) for s in seqs)
    e = ev[2]
    for f in ("at", "kind", "actor_kind", "actor_service_account_id", "actor_station_id", "actor_name", "work_order_id", "work_item_id",
              "target_station_id", "from_state", "to_state", "attempt", "detail"):
        assert f in e, f
    assert e["actor_kind"] == "service_account" and e["actor_name"] == "manager" and e["target_station_id"] == fl.stations["impl-manager"]
    assert e["detail"]["parent_title"] == "Do it"


@case("S7", "D6.1 SPEC §5.5: after_seq / before_seq bound the list; only before_seq is descending; kind filter repeatable; cursors bind filters")
def test_history_filters(app, fl, member):
    wo, _ = make_history(app, fl, member)
    a = app.admin
    allv = a.pages(f"/work_orders/{wo['id']}/history")
    mid = allv[3]["seq"]
    assert [e["seq"] for e in a.pages(f"/work_orders/{wo['id']}/history", after_seq=mid)] == [e["seq"] for e in allv if e["seq"] > mid]
    desc = a.pages(f"/work_orders/{wo['id']}/history", before_seq=mid, limit=2)
    assert [e["seq"] for e in desc] == sorted([e["seq"] for e in allv if e["seq"] < mid], reverse=True)
    both = a.pages(f"/work_orders/{wo['id']}/history", after_seq=allv[0]["seq"], before_seq=mid)
    assert [e["seq"] for e in both] == [e["seq"] for e in allv if allv[0]["seq"] < e["seq"] < mid]
    only = a.ok(a.get(f"/work_orders/{wo['id']}/history", kind=["returned", "submitted"]))["data"]
    assert {e["kind"] for e in only} == {"returned", "submitted"}
    first = a.ok(a.get(f"/work_orders/{wo['id']}/history", limit=1))
    problem_check(a.get(f"/work_orders/{wo['id']}/history", limit=1, after=first["next_cursor"], kind="returned"), 400, "invalid_cursor")


@case("S7", "R-SSE D9.1: the SSE stream: text/event-stream, no-store, `retry`, frames `event: history_event`, `id: <seq>`, JSON data, all events in seq order")
def test_sse_basic(app, fl, member):
    wo, _ = make_history(app, fl, member)
    want = app.admin.pages(f"/work_orders/{wo['id']}/history")
    r, frames = read_sse(app.base, f"/rest/v1/work_orders/{wo['id']}/history/stream", app.admin.token, want=len(want))
    assert r.headers["content-type"].startswith("text/event-stream") and "no-store" in r.headers["cache-control"]
    ev = events_of(frames)
    assert [f["id"] for f in ev] == [str(e["seq"]) for e in want] and [f["data"] for f in ev] == want  # same events as the list (§9.3)
    assert any(f.get("retry") == "3000" for f in frames)


@case("S7", "R-SSE D9.1: Last-Event-ID or ?after_seq resumes after that seq; the header wins over the query; a cursor above max waits")
def test_sse_resume(app, fl, member):
    wo, _ = make_history(app, fl, member)
    seqs = [e["seq"] for e in app.admin.pages(f"/work_orders/{wo['id']}/history")]
    path = f"/rest/v1/work_orders/{wo['id']}/history/stream"
    _, f1 = read_sse(app.base, path, app.admin.token, headers={"Last-Event-ID": str(seqs[2])}, want=len(seqs) - 3)
    assert [int(f["id"]) for f in events_of(f1)] == seqs[3:]
    _, f2 = read_sse(app.base, path, app.admin.token, params={"after_seq": seqs[4]}, want=len(seqs) - 5)
    assert [int(f["id"]) for f in events_of(f2)] == seqs[5:]
    _, f3 = read_sse(app.base, path, app.admin.token, headers={"Last-Event-ID": str(seqs[5])}, params={"after_seq": seqs[0]}, want=len(seqs) - 6)
    assert [int(f["id"]) for f in events_of(f3)] == seqs[6:]
    r, f4 = read_sse(app.base, path, app.admin.token, params={"after_seq": seqs[-1] + 10_000_000}, timeout=2.5)
    assert r.status_code == 200 and events_of(f4) == []


@case("S7", "R-SSE D9.1 SPEC §6.1: a malformed cursor is a 422 Problem before the stream starts; no token 401; unreadable Work Order 404")
def test_sse_errors(app, fl, member):
    wo, _ = make_history(app, fl, member, 1)
    path = f"/rest/v1/work_orders/{wo['id']}/history/stream"
    r, _ = read_sse(app.base, path, app.admin.token, params={"after_seq": "abc"})
    problem_check(r, 422, "invalid_field")
    r, _ = read_sse(app.base, path, app.admin.token, headers={"Last-Event-ID": "-1"})
    assert r.status_code == 422
    problem_check(httpx.get(app.base + path), 401, "unauthorized")
    other = make_floor(app)
    r, _ = read_sse(app.base, path, other.workers["manager"].token)
    problem_check(r, 404, "not_found")
    r, _ = read_sse(app.base, f"/rest/v1/work_orders/{uuid.uuid4()}/history/stream", app.admin.token)
    problem_check(r, 404, "not_found")


@case("S7", "R-SSE D9.1: events written while a client is connected arrive live, once, in order; heartbeat comments keep the stream alive (<= 30 s, 1 s configured)")
def test_sse_live_and_heartbeat(app, fl, member):
    wo = submit(member, fl)
    path = f"/rest/v1/work_orders/{wo['id']}/history/stream"
    mgr = fl.workers["manager"]

    def writer():
        time.sleep(1.5)
        for _ in range(3):
            child(mgr, fl, wo["id"])
    t = threading.Thread(target=writer)
    t.start()
    _, frames = read_sse(app.base, path, app.admin.token, want=8, timeout=10)
    t.join()
    assert [f["data"]["kind"] for f in events_of(frames)] == ["submitted", "committed"] + ["created", "committed"] * 3
    assert any(f.get("comment") == "heartbeat" for f in frames)


@case("S7", "R-SSE D9.1 R-SSE: reconnecting from every cursor while writers run yields every event after it exactly once, in seq order")
def test_sse_reconnect_exactly_once(app, fl, member):
    wo = submit(member, fl)
    mgr = fl.workers["manager"]
    stop = threading.Event()
    made = []

    def writer():
        while not stop.is_set() and len(made) < 12:
            made.append(child(Rest(app.base, mgr.token), fl, wo["id"])["id"])
    t = threading.Thread(target=writer)
    t.start()
    path = f"/rest/v1/work_orders/{wo['id']}/history/stream"
    seen, cursor = [], 0
    for _ in range(40):  # connect, read a bit, drop, reconnect from the last seq processed
        _, fr = read_sse(app.base, path, app.admin.token, headers={"Last-Event-ID": str(cursor)}, want=3, timeout=1.5)
        for f in events_of(fr):
            seen.append(int(f["id"]))
            cursor = int(f["id"])
        if len(made) >= 12 and len(seen) >= 26:
            break
    stop.set()
    t.join()
    final = [e["seq"] for e in app.admin.pages(f"/work_orders/{wo['id']}/history")]
    _, fr = read_sse(app.base, path, app.admin.token, headers={"Last-Event-ID": str(cursor)}, want=len(final), timeout=2)
    seen += [int(f["id"]) for f in events_of(fr)]
    assert seen == final  # no loss, no duplicate, in order


@case("S7", "R-SSE D9.2.4 D8.2: a Station Worker's stream carries only events of Work Items it may read, and the cursor still advances over skipped seqs")
def test_sse_visibility(app, fl, member):
    # children are not returned: a Work Item gets children only while in handoff or in work (T2)
    wo = submit(member, fl)
    cs = [child(fl.workers["manager"], fl, wo["id"]) for _ in range(2)]
    bw = fl.workers["build"]
    g = child(fl.workers["impl-manager"], fl, cs[0]["id"], "build")
    path = f"/rest/v1/work_orders/{wo['id']}/history/stream"
    _, fr = read_sse(app.base, path, bw.token, timeout=2.5)
    ev = events_of(fr)
    assert [(f["data"]["work_item_id"], f["data"]["kind"]) for f in ev] == [(g["id"], "created"), (g["id"], "committed")]
    r, _ = read_sse(app.base, path, fl.workers["review"].token)
    problem_check(r, 404, "not_found")  # nothing readable in this Work Order
    last = int(ev[-1]["id"])
    t = threading.Timer(1.0, lambda: child(fl.workers["impl-manager"], fl, cs[1]["id"], "review"))  # build cannot read this one
    t2 = threading.Timer(1.5, lambda: child(fl.workers["impl-manager"], fl, cs[0]["id"], "build"))  # build can
    t.start(); t2.start()
    _, fr = read_sse(app.base, path, bw.token, headers={"Last-Event-ID": str(last)}, want=1, timeout=8)
    new = events_of(fr)
    assert len(new) == 1 and int(new[0]["id"]) > last + 1 and new[0]["data"]["kind"] == "created"  # a skipped seq lies between


@case("S7", "R-SSE D9.3 D7.7: the stream ends with `event: closing` (token_revoked) when the token is revoked, and the connection closes")
def test_sse_closes_on_revocation(app, fl, member):
    wo = submit(member, fl)
    tok = app.admin.ok(app.admin.post("/me/api_tokens", {"name": "sse", "scopes": ["read"]}), 201)
    threading.Timer(1.0, lambda: app.admin.delete(f"/api_tokens/{tok['id']}")).start()
    _, fr = read_sse(app.base, f"/rest/v1/work_orders/{wo['id']}/history/stream", tok["secret"], timeout=40, stop_on={"closing"})
    closing = [f for f in fr if f.get("event") == "closing"]
    assert closing and closing[0]["data"]["reason"] == "token_revoked"


@case("S7", "R-SSE D9.1 D8.4: the stream needs the read scope")
def test_sse_needs_read_scope(app, fl, member):
    wo = submit(member, fl)
    w = app.user("member", scopes=["work"])
    r, _ = read_sse(app.base, f"/rest/v1/work_orders/{wo['id']}/history/stream", w.token)
    problem_check(r, 403, "forbidden")
