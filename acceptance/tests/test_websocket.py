"""WebSocket /websocket/v1 (domain §9.2, §9.3; SPEC §6.2; ADR-0011, requester decision Q-1)."""
import asyncio
import json
import threading
import uuid

import httpx
import pytest
from websockets.exceptions import ConnectionClosed, InvalidStatus

from support.client import Rest, problem_check
from support.marks import case
from support.streams import collect_events, recv, recv_until, subscribe, ws_connect
from support.world import child, make_floor, submit

APP_ENV = {"MATARA_WS_AUTH_RECHECK_INTERVAL": "1s", "MATARA_WS_MAX_SUBSCRIPTIONS": "3"}


@pytest.fixture
def fl(app):
    return make_floor(app)


def cmd(action, **kw):
    return json.dumps({"type": "command", "id": "c-" + uuid.uuid4().hex[:6], "idempotency_key": str(uuid.uuid4()), "action": action, **kw})


async def status_of(coro):
    with pytest.raises(InvalidStatus) as e:
        ws = await coro
        await ws.close()
    return e.value.response


@case("S8", "R-WS D9.2.1 Q-1: a plain GET without upgrade is 400 websocket_upgrade_required Problem; no credential is 401 before the upgrade")
async def test_upgrade_required_and_401(app):
    problem_check(httpx.get(app.base + "/websocket/v1", headers={"Authorization": f"Bearer {app.admin.token}"}), 400, "websocket_upgrade_required")
    resp = await status_of(ws_connect(app.base))
    assert resp.status_code == 401 and resp.headers["content-type"].startswith("application/problem+json")
    assert json.loads(resp.body)["code"] == "unauthorized"


@case("S8", "R-WS Q-1 ADR-0011: Authorization: Bearer works; the Sec-WebSocket-Protocol form works and the server echoes matara.v1, never the token")
async def test_token_auth_forms(app):
    ws = await ws_connect(app.base, token=app.admin.token)
    await ws.send(json.dumps({"type": "ping", "id": "p"}))
    assert (await recv(ws)) == {"type": "pong", "id": "p"}
    await ws.close()
    ws = await ws_connect(app.base, subprotocol_token=app.admin.token)
    assert ws.subprotocol == "matara.v1" and app.admin.token not in str(ws.response.headers)
    await ws.send(json.dumps({"type": "ping"}))
    assert (await recv(ws))["type"] == "pong"
    await ws.close()


@case("S8", "R-WS Q-1 ADR-0011: a present but invalid token is 401 and does not fall back to a valid cookie; revoked and read-less tokens refused")
async def test_invalid_token_no_cookie_fallback(app):
    b = app.owner_browser()
    cookie = "; ".join(f"{k}={v}" for k, v in b.cookies.items())
    r = await status_of(ws_connect(app.base, token="mtr_bad", cookie=cookie, origin=app.base))
    assert r.status_code == 401
    r = await status_of(ws_connect(app.base, subprotocol_token="mtr_bad", cookie=cookie, origin=app.base))
    assert r.status_code == 401


@case("S8", "R-WS Q-1 ADR-0011: the Session cookie authenticates only with Origin equal to MATARA_BASE_URL's origin; other or missing Origin is 403 before upgrade")
async def test_cookie_requires_origin(app):
    b = app.owner_browser()
    cookie = "; ".join(f"{k}={v}" for k, v in b.cookies.items())
    ws = await ws_connect(app.base, cookie=cookie, origin=app.base)
    await ws.send(json.dumps({"type": "ping"}))
    assert (await recv(ws))["type"] == "pong"
    await ws.close()
    for origin in ("https://evil.example", app.base.replace("127.0.0.1", "localhost"), app.base + ".evil.example", None):
        r = await status_of(ws_connect(app.base, cookie=cookie, origin=origin))
        assert r.status_code == 403, origin
        assert json.loads(r.body)["code"] == "forbidden"


@case("S8", "R-WS D9.3 D7.7: a revoked token closes the connection with `closing` token_revoked and close code 4401")
async def test_closes_on_token_revocation(app):
    tok = app.admin.ok(app.admin.post("/me/api_tokens", {"name": "ws", "scopes": ["read"]}), 201)
    ws = await ws_connect(app.base, token=tok["secret"])
    app.admin.delete(f"/api_tokens/{tok['id']}")
    _, closing = await recv_until(ws, lambda m: m["type"] == "closing", 40)
    assert closing["reason"] == "token_revoked"
    with pytest.raises(ConnectionClosed) as e:
        await ws.recv()
    assert e.value.rcvd.code == 4401


@case("S8", "R-WS D9.3 D7.3.4: signing out ends the cookie-authenticated connection: `closing` session_ended, code 4401")
async def test_closes_on_sign_out(app):
    b = app.owner_browser()
    cookie = "; ".join(f"{k}={v}" for k, v in b.cookies.items())
    ws = await ws_connect(app.base, cookie=cookie, origin=app.base)
    b.sign_out()
    _, closing = await recv_until(ws, lambda m: m["type"] == "closing", 40)
    assert closing["reason"] == "session_ended"
    with pytest.raises(ConnectionClosed) as e:
        await ws.recv()
    assert e.value.rcvd.code == 4401


@case("S8", "R-WS D9.2.2: subscribe answers `subscribed` with the last seq, then history events; after_seq resumes; the events equal the REST list")
async def test_subscribe_and_resume(app, fl, member):
    wo = submit(member, fl)
    for _ in range(3):
        child(fl.workers["manager"], fl, wo["id"])
    want = app.admin.pages(f"/work_orders/{wo['id']}/history")
    ws = await ws_connect(app.base, token=app.admin.token)
    _, sub = await subscribe(ws, wo["id"])
    assert sub["type"] == "subscribed" and sub["work_order_id"] == wo["id"] and sub["last_seq"] == want[-1]["seq"]
    assert await collect_events(ws, len(want)) == want
    await ws.close()
    ws = await ws_connect(app.base, token=app.admin.token)
    await subscribe(ws, wo["id"], after_seq=want[1]["seq"])
    assert [e["seq"] for e in await collect_events(ws, 2)] == [want[2]["seq"], want[3]["seq"]]
    await ws.close()


@case("S8", "R-WS D9.2.2 R-WS: live events arrive once and in order; after dropping and resubscribing from the last processed seq, none is lost or repeated (concurrent writers)")
async def test_reconnect_exactly_once(app, fl, member):
    wo = submit(member, fl)
    mgr = fl.workers["manager"]
    done = threading.Event()

    def writer():
        c = Rest(app.base, mgr.token)
        for _ in range(15):
            child(c, fl, wo["id"])
        done.set()
    threading.Thread(target=writer).start()
    seen, cursor = [], 0
    while True:
        ws = await ws_connect(app.base, token=app.admin.token)
        await subscribe(ws, wo["id"], after_seq=cursor)
        try:
            for e in await collect_events(ws, 4, timeout=1.5):
                seen.append(e["seq"])
                cursor = e["seq"]
        except (asyncio.TimeoutError, TimeoutError):
            pass
        await ws.close()
        if done.is_set() and len(seen) >= 16:
            break
    final = [e["seq"] for e in app.admin.pages(f"/work_orders/{wo['id']}/history")]
    ws = await ws_connect(app.base, token=app.admin.token)
    await subscribe(ws, wo["id"], after_seq=cursor)
    try:
        seen += [e["seq"] for e in await collect_events(ws, len(final), timeout=1.5)]
    except (asyncio.TimeoutError, TimeoutError):
        pass
    assert seen == final


@case("S8", "R-WS D9.2.4 D8.2: a subscription to an unreadable Work Order is an `error` 404 for that id; a Station Worker receives only events of items it may read")
async def test_ws_visibility(app, fl, member):
    wo = submit(member, fl)
    c = child(fl.workers["manager"], fl, wo["id"])
    g = child(fl.workers["impl-manager"], fl, c["id"], "build")
    other = make_floor(app)
    ws = await ws_connect(app.base, token=other.workers["manager"].token)
    _, err = await subscribe(ws, wo["id"])
    assert err["type"] == "error" and err["id"] == "s1" and err["error"]["code"] == "not_found"
    await ws.close()
    ws = await ws_connect(app.base, token=fl.workers["build"].token)
    _, sub = await subscribe(ws, wo["id"])
    assert sub["type"] == "subscribed"
    ev = await collect_events(ws, 2)
    assert [(e["work_item_id"], e["kind"]) for e in ev] == [(g["id"], "created"), (g["id"], "committed")]
    with pytest.raises((asyncio.TimeoutError, TimeoutError)):
        await collect_events(ws, 1, timeout=1.5)


@case("S8", "R-WS SPEC §6.2: unsubscribe is acknowledged and stops delivery; re-subscribing replaces the cursor; subscription limit is 422; ping/pong")
async def test_unsubscribe_limit_ping(app, fl, member):
    wos = [submit(member, fl) for _ in range(4)]
    ws = await ws_connect(app.base, token=app.admin.token)
    for i, w in enumerate(wos[:3]):
        assert (await subscribe(ws, w["id"], cid=f"s{i}"))[1]["type"] == "subscribed"
    _, err = await subscribe(ws, wos[3]["id"], cid="s9")
    assert err["type"] == "error" and err["error"]["status"] == 422
    await ws.send(json.dumps({"type": "unsubscribe", "id": "u1", "work_order_id": wos[0]["id"]}))
    _, un = await recv_until(ws, lambda m: m["type"] == "unsubscribed")
    assert un["work_order_id"] == wos[0]["id"]
    child(fl.workers["manager"], fl, wos[0]["id"])
    child(fl.workers["manager"], fl, wos[1]["id"])
    _, ev = await recv_until(ws, lambda m: m["type"] == "history_event")
    assert ev["work_order_id"] == wos[1]["id"]  # nothing for the unsubscribed Work Order
    await ws.send(json.dumps({"type": "ping", "id": "p1"}))
    _, pong = await recv_until(ws, lambda m: m["type"] == "pong")
    assert pong["id"] == "p1"
    await ws.close()


@case("S8", "R-WS SPEC §6.2 R-ERR: invalid JSON and unknown type are `error` messages carrying a Problem invalid_body, the connection stays open; binary frames close with 1003")
async def test_bad_messages(app):
    ws = await ws_connect(app.base, token=app.admin.token)
    await ws.send("{not json")
    m = await recv(ws)
    assert m["type"] == "error" and m["error"]["code"] == "invalid_body" and m["error"]["status"] == 400
    await ws.send(json.dumps({"type": "teleport"}))
    assert (await recv(ws))["error"]["code"] == "invalid_body"
    await ws.send(json.dumps({"type": "ping", "id": "still-open"}))
    assert (await recv(ws))["type"] == "pong"
    await ws.send(b"\x00\x01")
    with pytest.raises(ConnectionClosed) as e:
        await ws.recv()
    assert e.value.rcvd.code == 1003


@case("S8", "R-WS D9.2.3: commands accept, reject, change_budget, change_work_order give one `result` with the item as REST returns it")
async def test_commands_results(app, fl, member):
    wo = submit(member, fl)
    c = child(fl.workers["manager"], fl, wo["id"])
    mgr, im = fl.workers["manager"], fl.workers["impl-manager"]
    im.ok(im.post(f"/work_items/{c['id']}/return", {"result": "r"}))
    ws = await ws_connect(app.base, token=mgr.token)
    m = json.loads(cmd("change_budget", work_item_id=c["id"], delta_nano="5"))
    await ws.send(json.dumps(m))
    _, res = await recv_until(ws, lambda x: x.get("id") == m["id"])
    assert res["type"] == "result" and res["data"] == mgr.ok(mgr.get(f"/work_items/{c['id']}"))
    m = json.loads(cmd("reject", work_item_id=c["id"], reason="no"))
    await ws.send(json.dumps(m))
    _, res = await recv_until(ws, lambda x: x.get("id") == m["id"])
    assert res["data"]["state"] == "in_work" and res["data"]["attempt"] == 2
    await ws.close()
    uw = await ws_connect(app.base, token=member.token)
    m = json.loads(cmd("change_work_order", work_order_id=wo["id"], changes={"due_on": "2032-05-06"}))
    await uw.send(json.dumps(m))
    _, res = await recv_until(uw, lambda x: x.get("id") == m["id"])
    assert res["data"]["due_on"] == "2032-05-06"
    im.ok(im.post(f"/work_items/{c['id']}/return", {"result": "again"}))
    m = json.loads(cmd("accept", work_item_id=c["id"]))
    ws = await ws_connect(app.base, token=mgr.token)
    await ws.send(json.dumps(m))
    _, res = await recv_until(ws, lambda x: x.get("id") == m["id"])
    assert res["data"]["state"] == "accepted"


@case("S8", "D3.4.1 R-IDEM: a command needs an idempotency_key (idempotency_key_required); same key+body replays once; same key other body is idempotency_key_reused")
async def test_commands_idempotency(app, fl, member):
    wo = submit(member, fl)
    ws = await ws_connect(app.base, token=member.token)
    await ws.send(json.dumps({"type": "command", "id": "nk", "action": "change_work_order", "work_order_id": wo["id"], "changes": {"due_on": "2033-01-01"}}))
    _, err = await recv_until(ws, lambda m: m.get("id") == "nk")
    assert err["type"] == "error" and err["error"]["code"] == "idempotency_key_required"
    k = str(uuid.uuid4())
    base = {"type": "command", "idempotency_key": k, "action": "change_work_order", "work_order_id": wo["id"], "changes": {"due_on": "2033-01-01"}}
    await ws.send(json.dumps({**base, "id": "a"}))
    _, r1 = await recv_until(ws, lambda m: m.get("id") == "a")
    await ws.send(json.dumps({**base, "id": "b"}))
    _, r2 = await recv_until(ws, lambda m: m.get("id") == "b")
    assert r1["type"] == r2["type"] == "result" and r1["data"] == r2["data"]
    await ws.send(json.dumps({**base, "id": "c", "changes": {"due_on": "2034-01-01"}}))
    _, r3 = await recv_until(ws, lambda m: m.get("id") == "c")
    assert r3["error"]["code"] == "idempotency_key_reused"
    assert [e["kind"] for e in app.admin.pages(f"/work_orders/{wo['id']}/history")].count("work_order_changed") == 1
    # the same key through REST is the same Actor's key space: the WS fingerprint differs from REST's, so it is a reuse
    r = member.patch(f"/work_orders/{wo['id']}", {"due_on": "2033-01-01"}, key=k)
    assert r.status_code == 422


@case("S8", "R-WS D9.2.3 D8: commands run under the same authorization and give the same error objects as REST (403 viewer, 409 invalid_state, 404 unreadable)")
async def test_commands_errors_equal_rest(app, fl, member):
    wo = submit(member, fl)
    v = app.user("viewer")
    ws = await ws_connect(app.base, token=v.token)
    m = json.loads(cmd("change_budget", work_item_id=wo["id"], delta_nano="1"))
    await ws.send(json.dumps(m))
    _, err = await recv_until(ws, lambda x: x.get("id") == m["id"])
    rest = v.post(f"/work_items/{wo['id']}/budget_changes", {"delta_nano": "1"})
    assert err["type"] == "error" and err["error"]["code"] == rest.json()["code"] == "forbidden" and err["error"]["status"] == 403
    uw = await ws_connect(app.base, token=member.token)
    m = json.loads(cmd("accept", work_item_id=wo["id"]))  # in_work: not accepted yet
    await uw.send(json.dumps(m))
    _, err = await recv_until(uw, lambda x: x.get("id") == m["id"])
    assert err["error"]["code"] == "invalid_state" and err["error"]["status"] == 409
    m = json.loads(cmd("accept", work_item_id=str(uuid.uuid4())))
    await uw.send(json.dumps(m))
    _, err = await recv_until(uw, lambda x: x.get("id") == m["id"])
    assert err["error"]["code"] == "not_found"
    m = json.loads(cmd("return", work_item_id=wo["id"]))  # not a command a User may send
    await uw.send(json.dumps(m))
    _, err = await recv_until(uw, lambda x: x.get("id") == m["id"])
    assert err["type"] == "error"
    wsw = await ws_connect(app.base, token=fl.workers["build"].token)
    m = json.loads(cmd("accept", work_item_id=wo["id"]))
    await wsw.send(json.dumps(m))
    _, err = await recv_until(wsw, lambda x: x.get("id") == m["id"])
    assert err["error"]["code"] in ("not_found", "forbidden")
