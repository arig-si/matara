"""Cursor pagination with a total order, and Idempotency Keys (domain §3.4, ADR-0005, ADR-0006)."""
import threading
import uuid

import pytest

from support.client import Rest, field_error, problem_check
from support.marks import case


def mk(a, n):
    return [a.ok(a.post("/service_accounts", {"name": f"pg-{uuid.uuid4().hex[:6]}-{i}", "role": "viewer"}), 201) for i in range(n)]


@case("S2", "R-PAGE: collections answer {data, next_cursor}; walking by cursor yields every item once, in a stable total order")
def test_walk_every_item_once(app):
    a = app.admin
    made = {x["id"] for x in mk(a, 7)}
    seen, after = [], None
    while True:
        body = a.ok(a.get("/service_accounts", limit=2, after=after))
        assert len(body["data"]) <= 2
        seen += [x["id"] for x in body["data"]]
        after = body["next_cursor"]
        if after is None:
            break
    assert len(seen) == len(set(seen)) and made <= set(seen)
    full = a.pages("/service_accounts")
    assert [x["id"] for x in full] == seen
    assert [(x["name"], x["id"]) for x in full] == sorted((x["name"], x["id"]) for x in full)  # order: name, id (SPEC §5.2)


@case("S2", "R-PAGE: default limit 50, max 200; next_cursor is null on the last page; no totals returned")
def test_limit_bounds(app):
    a = app.admin
    mk(a, 3)
    body = a.ok(a.get("/service_accounts", limit=200))
    assert body["next_cursor"] is None and "total" not in body
    field_error(a.get("/service_accounts", limit=0), "limit", "out_of_range")
    field_error(a.get("/service_accounts", limit=201), "limit", "out_of_range")


@case("S2", "R-PAGE: a malformed cursor, or one reused with other filters, is 400 invalid_cursor")
def test_invalid_cursor(app):
    a = app.admin
    mk(a, 3)
    problem_check(a.get("/service_accounts", after="garbage"), 400, "invalid_cursor")
    page = a.ok(a.get("/service_accounts", limit=1))
    assert page["next_cursor"]
    problem_check(a.get("/service_accounts", limit=1, after=page["next_cursor"], station_id=str(uuid.uuid4())), 400, "invalid_cursor")


@case("S2", "R-PAGE: items added between page fetches are never duplicated or skipped for those already passed (keyset)")
def test_stable_under_insert(app):
    a = app.admin
    mk(a, 4)
    first = a.ok(a.get("/service_accounts", limit=2))
    mk(a, 2)
    ids = [x["id"] for x in first["data"]]
    after = first["next_cursor"]
    while after:
        p = a.ok(a.get("/service_accounts", limit=2, after=after))
        ids += [x["id"] for x in p["data"]]
        after = p["next_cursor"]
    assert len(ids) == len(set(ids))


@case("S6", "R-PAGE: every collection of SPEC §5 pages (floors, revisions, groups, stations, outcomes, tokens, users, SAs)")
@pytest.mark.parametrize("path", ["/users", "/service_accounts", "/floors", "/floor_revisions", "/station_groups", "/stations",
                                  "/outcomes", "/me/api_tokens", "/work_orders", "/work_items", "/rejections", "/attachments", "/spend_reports"])
def test_every_collection_is_paged(app, path):
    body = app.admin.ok(app.admin.get(path, limit=1))
    assert set(body) == {"data", "next_cursor"}, path
    assert app.admin.get(path, after="x").status_code == 400


@case("S2", "R-IDEM D3.4.3: a write without Idempotency-Key is 400 idempotency_key_required (POST, PATCH, PUT, DELETE)")
def test_key_required(app):
    a = app.admin
    problem_check(a.post("/service_accounts", {"name": "nokey", "role": "viewer"}, key=False), 400, "idempotency_key_required")
    u = a.ok(a.post("/users", {"name": "k", "role": "viewer", "email": "k@example.test"}), 201)
    problem_check(a.patch(f"/users/{u['id']}", {"name": "k2"}, key=False), 400, "idempotency_key_required")
    problem_check(a.put(f"/users/{u['id']}/password", {"password": "a long password 1"}, key=False), 400, "idempotency_key_required")
    t = a.ok(a.post("/me/api_tokens", {"name": "t", "scopes": ["read"]}), 201)
    problem_check(a.delete(f"/me/api_tokens/{t['id']}", key=False), 400, "idempotency_key_required")


@case("S2", "R-IDEM D3.4.2: same key + same body returns the first result, flagged replayed, and changes nothing more")
def test_replay(app):
    a = app.admin
    k, body = str(uuid.uuid4()), {"name": f"idem-{uuid.uuid4().hex[:6]}", "role": "viewer"}
    r1 = a.post("/service_accounts", body, key=k)
    r2 = a.post("/service_accounts", body, key=k)
    assert r1.status_code == r2.status_code == 201 and r1.json() == r2.json()
    assert r2.headers.get("idempotent-replayed") == "true" and "idempotent-replayed" not in r1.headers
    assert len([x for x in a.pages("/service_accounts") if x["name"] == body["name"]]) == 1


@case("S2", "R-IDEM D3.4.2: the replay of a token creation returns the same secret and creates one token")
def test_replay_token_secret(app):
    a = app.admin
    k, body = str(uuid.uuid4()), {"name": "idem-tok", "scopes": ["read"]}
    t1, t2 = a.ok(a.post("/me/api_tokens", body, key=k), 201), a.ok(a.post("/me/api_tokens", body, key=k), 201)
    assert t1["secret"] == t2["secret"] and t1["id"] == t2["id"]


@case("S2", "R-IDEM D3.4.3: same key with a different body is 422 idempotency_key_reused; also across different endpoints")
def test_key_reuse(app):
    a = app.admin
    k = str(uuid.uuid4())
    a.ok(a.post("/service_accounts", {"name": f"r-{uuid.uuid4().hex[:6]}", "role": "viewer"}, key=k), 201)
    problem_check(a.post("/service_accounts", {"name": f"r-{uuid.uuid4().hex[:6]}", "role": "viewer"}, key=k), 422, "idempotency_key_reused")
    problem_check(a.post("/me/api_tokens", {"name": "other", "scopes": ["read"]}, key=k), 422, "idempotency_key_reused")


@case("S2", "R-IDEM D3.4.2: a refused request is replayed as the same refusal (first result is kept)")
def test_refusal_replayed(app):
    a = app.admin
    name = f"dup-{uuid.uuid4().hex[:6]}"
    a.ok(a.post("/service_accounts", {"name": name, "role": "viewer"}), 201)
    k = str(uuid.uuid4())
    r1 = a.post("/service_accounts", {"name": name, "role": "viewer"}, key=k)
    r2 = a.post("/service_accounts", {"name": name, "role": "viewer"}, key=k)
    assert r1.status_code == r2.status_code == 409 and r1.json()["code"] == "conflict"


@case("S2", "R-IDEM D3.4.1: keys are per Actor: two Actors may use the same key independently; Idempotency-Key > 255 chars is 422")
def test_keys_per_actor_and_length(app):
    a, m = app.admin, app.user("admin")
    k = str(uuid.uuid4())
    r1 = a.post("/service_accounts", {"name": f"pa-{uuid.uuid4().hex[:6]}", "role": "viewer"}, key=k)
    r2 = m.post("/service_accounts", {"name": f"pb-{uuid.uuid4().hex[:6]}", "role": "viewer"}, key=k)
    assert r1.status_code == r2.status_code == 201 and r1.json()["id"] != r2.json()["id"]
    field_error(a.post("/service_accounts", {"name": "x", "role": "viewer"}, key="k" * 256), "Idempotency-Key")


@case("S2", "R-IDEM D3.4: concurrent requests with one key take effect once and all get the same answer")
def test_concurrent_same_key(app):
    a = app.admin
    k, name = str(uuid.uuid4()), f"conc-{uuid.uuid4().hex[:6]}"
    out = []

    def go():
        out.append(Rest(app.base, a.token).post("/service_accounts", {"name": name, "role": "viewer"}, key=k))

    ts = [threading.Thread(target=go) for _ in range(8)]
    [t.start() for t in ts]
    [t.join() for t in ts]
    assert {r.status_code for r in out} == {201}
    assert len({r.json()["id"] for r in out}) == 1
    assert len([x for x in a.pages("/service_accounts") if x["name"] == name]) == 1


@case("S3", "R-IDEM D3.4.4: the key survives a restart of Matara (stored, not in memory)")
def test_key_survives_restart(app):
    a = app.admin
    k, body = str(uuid.uuid4()), {"name": f"rs-{uuid.uuid4().hex[:6]}", "role": "viewer"}
    r1 = a.post("/service_accounts", body, key=k)
    app.matara.restart()
    r2 = a.post("/service_accounts", body, key=k)
    assert r2.status_code == 201 and r2.json()["id"] == r1.json()["id"]
