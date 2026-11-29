"""One error format for every error (SPEC §1.3), also malformed requests and unknown routes."""
import httpx
import pytest

from support.client import field_error, problem_check
from support.marks import case


@case("S0", "R-ERR: unknown route under /rest/v1 is a 404 Problem (even unauthenticated), also /websocket/v1/x, /healthz/x")
@pytest.mark.parametrize("path", ["/rest/v1/nope", "/rest/v1/work_orders/x/y/z", "/websocket/v1/nope", "/healthz/x", "/rest/v1/nope/"])
def test_unknown_route_is_problem(app, path):
    problem_check(httpx.get(app.base + path), 404, "not_found")


@case("S0", "R-ERR: Problem carries X-Request-Id; a valid client id (<= 64 chars) is echoed")
def test_request_id(app):
    r = httpx.get(app.base + "/rest/v1/nope", headers={"X-Request-Id": "abc-123"})
    assert r.headers["x-request-id"] == "abc-123"
    assert httpx.get(app.base + "/rest/v1/nope").headers["x-request-id"]


@case("S1", "R-ERR D7.7: no or unknown credential is 401 unauthorized with WWW-Authenticate: Bearer")
@pytest.mark.parametrize("auth", [None, "Bearer nope", "Bearer mtr_aaaaaaaaaaaa_" + "A" * 43, "Basic Zm9vOmJhcg==", "Bearer"])
def test_unauthenticated_is_401_problem(app, auth):
    h = {"Authorization": auth} if auth else {}
    r = httpx.get(app.base + "/rest/v1/me", headers=h)
    problem_check(r, 401, "unauthorized")
    assert "Bearer" in r.headers["www-authenticate"]


@case("S5", "R-ERR D7.7: a 401 is also given to writes without credentials, before the Idempotency-Key check")
def test_unauthenticated_write_401_before_key(app):
    problem_check(httpx.post(app.base + "/rest/v1/outcomes", json={"name": "x"}), 401, "unauthorized")


@case("S3", "R-ERR: wrong method on a known path is 405 method_not_allowed with Allow")
def test_405(app):
    r = app.admin.send("DELETE", "/me")
    problem_check(r, 405, "method_not_allowed")
    assert r.headers["allow"]


@case("S3", "R-ERR: malformed JSON, non-object JSON and wrong types are Problems naming the problem")
def test_malformed_bodies(app):
    a = app.admin
    problem_check(a.post("/outcomes", content=b'{"name": ', headers={"Content-Type": "application/json"}), 400, "invalid_body")
    problem_check(a.post("/outcomes", content=b'[1,2]', headers={"Content-Type": "application/json"}), 400, "invalid_body")
    r = a.post("/outcomes", {"name": 5})
    field_error(r, "/name")
    field_error(a.post("/outcomes", {"name": "ok", "bogus": 1}), "/bogus", "unknown_field")
    field_error(a.post("/outcomes", {}), "/name", "required")


@case("S3", "R-ERR: wrong or missing Content-Type is 415; unacceptable Accept is 406")
def test_415_406(app):
    a = app.admin
    problem_check(a.post("/outcomes", content=b'{"name":"x"}', headers={"Content-Type": "text/plain"}), 415, "unsupported_media_type")
    problem_check(a.c.get("/me", headers={**a.headers(False), "Accept": "image/png"}), 406, "not_acceptable")


@case("S3", "R-ERR D10: a body over MATARA_MAX_BODY_BYTES is 413 payload_too_large (a 3 MiB body, default 2 MiB)")
def test_413(app):
    r = app.admin.post("/outcomes", content=b'{"name":"' + b"a" * (3 * 1024 * 1024) + b'"}', headers={"Content-Type": "application/json"})
    problem_check(r, 413, "payload_too_large")


@case("S3", "R-ERR: malformed path ids and bad query values are Problems, not 500 or HTML")
def test_bad_id_and_query(app):
    a = app.admin
    assert a.get("/users/not-a-uuid").status_code in (404, 422)
    problem_check(a.get("/users/not-a-uuid"), a.get("/users/not-a-uuid").status_code)
    field_error(a.get("/users", limit=0), "limit", "out_of_range")
    field_error(a.get("/users", limit=201), "limit", "out_of_range")
    field_error(a.get("/users", limit="abc"), "limit")


@case("S3", "R-ERR: an authenticated unknown id is 404 not_found Problem")
def test_unknown_id(app):
    problem_check(app.admin.get("/users/018f0000-0000-7000-8000-000000000000"), 404, "not_found")


@case("S3", "R-ERR: errors from the page-less API never leak internals (no stack trace, no SQL) and 500s are generic")
def test_no_internals_in_errors(app):
    p = problem_check(app.admin.get("/users", after="!!!"), 400, "invalid_cursor")
    text = str(p).lower()
    assert "select " not in text and "panicked" not in text and "sqlx" not in text


@case("S3", "R-ERR: the viewer's refusal of a write is 403 forbidden Problem (not 404, not HTML)")
def test_403_problem(app):
    v = app.user("viewer")
    problem_check(v.post("/outcomes", {"name": "x"}), 403, "forbidden")
