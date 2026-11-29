"""Machine authentication, scoped revocable API Tokens, REST refuses cookies/Sessions (domain §7.3.2, §7.7, §8.4, §1.6)."""
import time
from datetime import datetime, timedelta, timezone

import httpx

from support.client import ALL_SCOPES, Rest, field_error, problem_check
from support.marks import case
from support.world import make_floor


def future(sec=3600):
    return (datetime.now(timezone.utc) + timedelta(seconds=sec)).strftime("%Y-%m-%dT%H:%M:%S.%fZ")


@case("S3", "R-NOCOOKIE D7.3.2: REST never accepts a Session cookie, with or without a token elsewhere (401)")
def test_rest_refuses_session_cookie(app):
    b = app.owner_browser()
    cookies = "; ".join(f"{k}={v}" for k, v in b.cookies.items())
    assert cookies
    r = httpx.get(app.base + "/rest/v1/me", headers={"Cookie": cookies})
    problem_check(r, 401, "unauthorized")
    r = httpx.get(app.base + "/rest/v1/users", headers={"Cookie": cookies})
    problem_check(r, 401, "unauthorized")


@case("S5", "R-NOCOOKIE: a cookie never replaces a bad token and CSRF-style writes with a cookie are 401")
def test_cookie_with_bad_token_still_401(app):
    r = httpx.post(app.base + "/rest/v1/outcomes", json={"name": "x"},
                   headers={"Cookie": "__Host-matara_access=x; __Host-matara_refresh=y", "Authorization": "Bearer mtr_bad",
                            "Idempotency-Key": "k1"})
    problem_check(r, 401, "unauthorized")


@case("S3", "D7.7 R-TOKENS: GET /me for a User token returns the User; the secret is shown once and never again")
def test_me_and_secret_shown_once(app):
    b = app.owner_browser()
    secret = b.create_token("once", ["read"])
    me = Rest(app.base, secret)
    body = me.ok(me.get("/me"))
    assert body["kind"] == "user" and body["role"] == "owner"
    page = b.get("/account")
    assert secret not in page.text and secret[:16] in page.text  # only the prefix is shown afterwards
    listing = app.admin.ok(app.admin.get("/me/api_tokens"))["data"]
    assert all("secret" not in t for t in listing)


@case("S2", "R-TOKENS D1.6: a token created over REST has prefix = first 16 chars, sorted scopes, holder, no secret in lists")
def test_token_shape(app):
    a = app.admin
    t = a.ok(a.post("/me/api_tokens", {"name": "shape", "scopes": ["work", "read"]}), 201)
    assert t["secret"].startswith("mtr_") and t["prefix"] == t["secret"][:16]
    assert t["scopes"] == ["read", "work"] and t["holder"]["kind"] == "user" and t["revoked_at"] is None
    got = [x for x in a.pages("/me/api_tokens") if x["id"] == t["id"]][0]
    assert "secret" not in got


@case("S2", "R-TOKENS D1.6: several tokens per holder, each revoked on its own; revoked token is 401 at once")
def test_revoke_one_token_only(app):
    a = app.admin
    t1 = a.ok(a.post("/me/api_tokens", {"name": "a", "scopes": ["read"]}), 201)
    t2 = a.ok(a.post("/me/api_tokens", {"name": "b", "scopes": ["read"]}), 201)
    assert a.delete(f"/me/api_tokens/{t1['id']}").status_code == 204
    problem_check(Rest(app.base, t1["secret"]).get("/me"), 401, "unauthorized")
    assert Rest(app.base, t2["secret"]).get("/me").status_code == 200
    assert a.delete(f"/me/api_tokens/{t1['id']}").status_code == 204  # revoking again is a no-op


@case("S2", "R-TOKENS D7.7.3: an expired token is 401; expires_at in the past is refused at creation")
def test_expired_token(app):
    a = app.admin
    field_error(a.post("/me/api_tokens", {"name": "x", "scopes": ["read"], "expires_at": "2001-01-01T00:00:00Z"}), "/expires_at")
    t = a.ok(a.post("/me/api_tokens", {"name": "soon", "scopes": ["read"], "expires_at": future(2)}), 201)
    r = Rest(app.base, t["secret"])
    assert r.get("/me").status_code == 200
    time.sleep(3)
    problem_check(r.get("/me"), 401, "unauthorized")


@case("S2", "R-TOKENS D8.4: scopes must be non-empty, known and unique")
def test_scope_validation(app):
    a = app.admin
    field_error(a.post("/me/api_tokens", {"name": "x", "scopes": []}), "/scopes")
    field_error(a.post("/me/api_tokens", {"name": "x", "scopes": ["root"]}), "/scopes/0")
    field_error(a.post("/me/api_tokens", {"name": "x", "scopes": ["read", "read"]}), "/scopes/1")


@case("S2", "R-TOKENS D8.4: a token may do only what both holder and scopes allow (read-only token cannot write; no scope no read)")
def test_scope_enforced(app):
    ro = Rest(app.base, app.admin.ok(app.admin.post("/me/api_tokens", {"name": "ro", "scopes": ["read"]}), 201)["secret"])
    problem_check(ro.post("/users", {"name": "n", "role": "viewer"}), 403, "forbidden")
    assert ro.get("/users").status_code == 200
    adm_only = Rest(app.base, app.admin.ok(app.admin.post("/me/api_tokens", {"name": "ad", "scopes": ["admin"]}), 201)["secret"])
    problem_check(adm_only.get("/users"), 403, "forbidden")
    assert adm_only.get("/me").status_code == 200  # ReadMe needs no scope


@case("S3", "R-TOKENS D8.4: a viewer cannot create a token with scopes beyond its rights on the account page (no token is made)")
def test_scope_ceiling_user_page(app):
    a = app.admin
    a.ok(a.post("/users", {"name": "V", "email": "v-ceil@example.test", "role": "viewer", "password": "long enough password"}), 201)
    b = app.browser()
    assert b.sign_in("v-ceil@example.test", "long enough password").status_code == 303
    form = b.get("/account/tokens/new")
    r = b.post("/account/tokens", {"name": "x", "scopes": ["read", "work"], "csrf": b.csrf(form.text)})
    assert r.status_code in (400, 403, 422)
    from support.client import TOKEN_RE
    assert not TOKEN_RE.search(r.text)


@case("S2", "R-TOKENS D8.4: effective rights are the intersection of holder and scopes: a demoted admin's admin-scoped token stops working")
def test_demoted_holder_loses_power(app):
    a = app.admin
    pw = "long enough password"
    u = a.ok(a.post("/users", {"name": "Dem", "email": "dem@example.test", "role": "admin", "password": pw}), 201)
    b = app.browser()
    assert b.sign_in("dem@example.test", pw).status_code == 303
    tok = Rest(app.base, b.create_token("adm", ALL_SCOPES))
    assert tok.get("/users").status_code == 200
    a.ok(a.patch(f"/users/{u['id']}", {"role": "viewer"}))
    assert tok.get("/users").status_code == 200  # read still allowed
    problem_check(tok.post("/users", {"name": "n", "role": "viewer"}), 403, "forbidden")


@case("S2", "R-TOKENS D8.4: Service Account tokens: ceilings by role and Station Worker (read, work only)")
def test_scope_ceiling_service_account(app):
    a = app.admin
    fl = make_floor(app, workers=False)
    sw = a.ok(a.post("/service_accounts", {"name": "sw-ceil", "station_id": fl.stations["build"]}), 201)
    field_error(a.post(f"/service_accounts/{sw['id']}/api_tokens", {"name": "x", "scopes": ["floors:write"]}), "/scopes/0", "scope_exceeds_holder")
    ok = a.ok(a.post(f"/service_accounts/{sw['id']}/api_tokens", {"name": "x", "scopes": ["read", "work"]}), 201)
    me = Rest(app.base, ok["secret"]).get("/me").json()
    assert me["kind"] == "service_account" and me["station_id"] == fl.stations["build"]
    viewer_sa = a.ok(a.post("/service_accounts", {"name": "sa-viewer-ceil", "role": "viewer"}), 201)
    field_error(a.post(f"/service_accounts/{viewer_sa['id']}/api_tokens", {"name": "x", "scopes": ["work"]}), "/scopes/0", "scope_exceeds_holder")


@case("S2", "R-TOKENS: revoking any token is admin+; a User may revoke only their own; another's is 404")
def test_revoke_any_token_rights(app):
    a = app.admin
    m = app.user("member")
    t = a.ok(a.post("/me/api_tokens", {"name": "victim", "scopes": ["read"]}), 201)
    assert m.delete(f"/me/api_tokens/{t['id']}").status_code == 404
    assert m.delete(f"/api_tokens/{t['id']}").status_code in (403, 404)
    assert a.delete(f"/api_tokens/{t['id']}").status_code == 204
    problem_check(Rest(app.base, t["secret"]).get("/me"), 401, "unauthorized")


@case("S3", "R-TOKENS: token creation without the admin scope is refused for REST; a narrow leaked token cannot mint tokens (SPEC §3.2 note)")
def test_narrow_token_cannot_mint(app):
    m = app.user("member")
    problem_check(m.post("/me/api_tokens", {"name": "x", "scopes": ["read"]}), 403, "forbidden")


@case("S2", "R-TOKENS D8.4: last_used_at is set after use")
def test_last_used_at(app):
    a = app.admin
    t = a.ok(a.post("/me/api_tokens", {"name": "used", "scopes": ["read"]}), 201)
    assert t["last_used_at"] is None
    Rest(app.base, t["secret"]).get("/me")
    got = [x for x in a.pages("/me/api_tokens") if x["id"] == t["id"]][0]
    assert got["last_used_at"] is not None
