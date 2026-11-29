"""SSE and WebSocket client helpers."""
import asyncio
import json
import time

import httpx
import websockets


def read_sse(base, path, token, headers=None, params=None, want=None, timeout=5.0, stop_on=None):
    """Read an SSE stream until `want` history events arrived, or `timeout` seconds, or an event named in stop_on.
    Returns (response, frames); a frame is {"event","id","data","comment","retry"}. A non-200 answer returns (response, [])."""
    import queue
    import threading
    h = {"Authorization": f"Bearer {token}", "Accept": "text/event-stream", **(headers or {})}
    client = httpx.Client(base_url=base, timeout=httpx.Timeout(10, read=timeout + 5))
    req = client.build_request("GET", path, headers=h, params=params)
    r = client.send(req, stream=True)
    if r.status_code != 200:
        r.read()
        client.close()
        return r, []
    q: queue.Queue = queue.Queue()

    def pump():
        try:
            for line in r.iter_lines():
                q.put(line)
        except Exception:
            pass
        q.put(None)
    threading.Thread(target=pump, daemon=True).start()
    frames, cur, end = [], {}, time.time() + timeout
    try:
        while time.time() < end:
            try:
                line = q.get(timeout=max(0.05, min(0.5, end - time.time())))
            except queue.Empty:
                continue
            if line is None:
                break
            if line == "":
                if cur:
                    frames.append(cur)
                    if stop_on and cur.get("event") in stop_on:
                        break
                    if want is not None and len(events_of(frames)) >= want:
                        break
                cur = {}
            elif line.startswith(":"):
                cur["comment"] = line[1:].strip()
            else:
                k, _, v = line.partition(":")
                v = v.lstrip(" ")
                cur[k] = json.loads(v) if k == "data" else v
    finally:
        r.close()
        client.close()
    return r, frames


def events_of(frames):
    return [f for f in frames if f.get("event") == "history_event"]


async def ws_connect(base, token=None, subprotocol_token=None, cookie=None, origin=None, **kw):
    url = base.replace("http://", "ws://") + "/websocket/v1"
    headers = dict(kw.pop("headers", {}))
    sub = None
    if token:
        headers["Authorization"] = f"Bearer {token}"
    if subprotocol_token:
        sub = ["matara.v1", f"matara.bearer.{subprotocol_token}"]
    if cookie:
        headers["Cookie"] = cookie
    return await websockets.connect(url, additional_headers=headers, subprotocols=sub, origin=origin, open_timeout=5, **kw)


async def recv(ws, timeout=5.0):
    return json.loads(await asyncio.wait_for(ws.recv(), timeout))


async def recv_until(ws, pred, timeout=8.0):
    """Collect messages until pred(msg) is true; returns (all messages, the matching one)."""
    end = time.time() + timeout
    got = []
    while time.time() < end:
        m = await recv(ws, max(0.1, end - time.time()))
        got.append(m)
        if pred(m):
            return got, m
    raise TimeoutError(f"no matching message; got {got}")


async def subscribe(ws, wo_id, after_seq=None, cid="s1"):
    msg = {"type": "subscribe", "id": cid, "work_order_id": wo_id}
    if after_seq is not None:
        msg["after_seq"] = after_seq
    await ws.send(json.dumps(msg))
    return await recv_until(ws, lambda m: m.get("id") == cid and m["type"] in ("subscribed", "error"))


async def collect_events(ws, n, timeout=8.0):
    out = []
    end = time.time() + timeout
    while len(out) < n and time.time() < end:
        m = await recv(ws, max(0.1, end - time.time()))
        if m["type"] == "history_event":
            out.append(m["event"])
    return out
