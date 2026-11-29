"""Password strategy, Sessions and the server-side pages (domain §7.1, §7.3; SPEC §7; ADR-0008)."""
import time

import httpx

from support.client import Rest
from support.marks import case

APP_ENV = {"MATARA_SESSION_ACCESS_TTL": "3s", "MATARA_SESSION_ABSOLUTE_TTL": "8s", "MATARA_SIGNIN_MAX_ATTEMPTS": "3"}
OWNER_EMAIL, OWNER_PW = "owner@example.test", "correct horse battery staple"


@case("S3", "R-PW R-PAGES D7.1.1: sign-in page offers the password form and no OIDC button when OIDC is off")
def test_sign_in_page(app):
    r = app.browser().get("/auth/sign-in")
    assert r.status_code == 200 and "text/html" in r.headers["content-type"]
    assert 'name="password"' in r.text and "single sign-on" not in r.text.lower()
    assert "default-src 'self'" in r.headers["content-security-policy"]
    assert r.headers["x-content-type-options"] == "nosniff"


@case("S3", "R-PW D7.3.2: sign-in sets HttpOnly, Secure, SameSite=Lax cookies; 303 to /account; the account page shows the User")
def test_sign_in_cookies(app):
    b = app.browser()
    r = b.sign_in(OWNER_EMAIL, OWNER_PW)
    assert r.status_code == 303 and r.headers["location"].endswith("/account")
    lines = r.headers.get_list("set-cookie")
    assert len(lines) >= 2
    for line in lines:
        low = line.lower()
        if "presession" in low:
            continue
        assert "httponly" in low and "secure" in low and "samesite=lax" in low, line
    page = b.get("/account")
    assert page.status_code == 200 and OWNER_EMAIL in page.text


@case("S3", "R-PW D7.1.1: wrong password and unknown email give the same generic 401 page; no user enumeration")
def test_sign_in_failure_generic(app):
    b1, b2 = app.browser(), app.browser()
    r1 = b1.sign_in(OWNER_EMAIL, "wrong password 12345")
    r2 = b2.sign_in("nobody@example.test", "wrong password 12345")
    assert r1.status_code == r2.status_code == 401
    assert "text/html" in r1.headers["content-type"]
    for r in (r1, r2):
        assert not any(w in r.text.lower() for w in ("no such user", "unknown user", "not found", "does not exist"))
    assert OWNER_EMAIL not in r2.text


@case("S3", "R-PW D7.1.1: POST sign-in without a valid CSRF/pre-session token is refused and creates no Session")
def test_sign_in_needs_csrf(app):
    b = app.browser()
    b.get("/auth/sign-in")
    r = b.post("/auth/sign-in", {"email": OWNER_EMAIL, "password": OWNER_PW, "csrf": "forged"})
    assert r.status_code in (400, 403)
    assert b.get("/account").status_code == 303


@case("S3", "R-PW D7.3.2: /account without a Session is 303 to sign-in; open redirects through return_to are refused")
def test_account_requires_session_and_return_to(app):
    r = app.browser().get("/account")
    assert r.status_code == 303 and "/auth/sign-in" in r.headers["location"]
    b = app.browser()
    r = b.sign_in(OWNER_EMAIL, OWNER_PW, return_to="https://evil.example/x")
    assert r.status_code == 303 and "evil.example" not in r.headers["location"]


@case("S3", "R-PW D7.3.4 R-PAGES: sign-out revokes the Session at once (the old cookie no longer works), clears cookies, goes to signed-out")
def test_sign_out(app):
    b = app.owner_browser()
    old = dict(b.cookies)
    r = b.sign_out()
    assert r.status_code == 303 and r.headers["location"].endswith("/auth/signed-out")
    assert app.browser().get("/auth/signed-out").status_code == 200
    replay = app.browser()
    replay.cookies = old
    assert replay.get("/account").status_code == 303


@case("S3", "R-PW R-PAGES: sign-out and token pages are CSRF-checked and need the right Origin")
def test_sign_out_csrf(app):
    b = app.owner_browser()
    assert b.post("/auth/sign-out", {"csrf": "forged"}).status_code in (400, 403)
    page = b.get("/account")
    assert b.post("/auth/sign-out", {"csrf": b.csrf(page.text)}, headers={"Origin": "https://evil.example"}).status_code in (400, 403)
    assert b.get("/account").status_code == 200  # still signed in


@case("S3", "R-PW D7.3.1: access expires after its TTL but the refresh cookie renews it inline (rotation); the Session ends at its absolute expiry")
def test_refresh_and_absolute_expiry(app):
    b = app.owner_browser()
    refresh0 = b.cookies["__Host-matara_refresh"]
    time.sleep(3.5)  # access TTL (3 s) is over, absolute (8 s) is not
    assert b.get("/account").status_code == 200
    assert b.cookies["__Host-matara_refresh"] != refresh0  # rotated on use
    time.sleep(5)    # past the absolute TTL: no refresh extends the Session
    r = b.get("/account")
    assert r.status_code == 303 and "/auth/sign-in" in r.headers["location"]


@case("S3", "R-PW D7.3.1 ADR-0008: reusing an already-rotated refresh token ends the Session (theft signal)")
def test_refresh_reuse_revokes(app):
    b = app.owner_browser()
    stolen = dict(b.cookies)
    time.sleep(3.2)
    assert b.get("/account").status_code == 200  # rotates
    thief = app.browser()
    thief.cookies = {**b.cookies, "__Host-matara_refresh": stolen["__Host-matara_refresh"], "__Host-matara_access": stolen["__Host-matara_access"]}
    thief.get("/account")
    assert b.get("/account").status_code == 303  # the legitimate Session was revoked too


@case("S3", "R-PW D7.1.1: sign-in is throttled per email after MATARA_SIGNIN_MAX_ATTEMPTS failures: 429 page")
def test_throttle(app):
    email = "throttle@example.test"
    app.admin.ok(app.admin.post("/users", {"name": "T", "email": email, "role": "viewer", "password": "long enough password"}), 201)
    codes = [app.browser().sign_in(email, "bad password here 1").status_code for _ in range(5)]
    assert codes[:3] == [401] * 3 and 429 in codes[3:]
    assert app.browser().sign_in(email, "long enough password").status_code == 429


@case("S3", "R-PAGES D7.7: the personal token page creates a scoped token whose secret is shown once with no-store; revoke via the page")
def test_token_page_flow(app):
    b = app.owner_browser()
    secret = b.create_token("page-token", ["read", "work"])
    assert Rest(app.base, secret).get("/me").status_code == 200
    acct = b.get("/account")
    assert "page-token" in acct.text and secret not in acct.text
    tok = [t for t in app.admin.pages("/me/api_tokens") if t["name"] == "page-token"][0]
    r = b.post(f"/account/tokens/{tok['id']}/revoke", {"csrf": b.csrf(acct.text)})
    assert r.status_code == 303 and r.headers["location"].endswith("/account")
    assert Rest(app.base, secret).get("/me").status_code == 401


@case("S3", "R-PAGES D7.1: error pages are HTML (never Problem JSON, no stack trace) for unknown page routes; JSON when Accept prefers JSON")
def test_error_pages(app):
    r = httpx.get(app.base + "/no/such/page", headers={"Accept": "text/html"})
    assert r.status_code == 404 and "text/html" in r.headers["content-type"] and "panicked" not in r.text
    r = httpx.get(app.base + "/no/such/page", headers={"Accept": "application/json"})
    assert r.status_code == 404 and r.headers["content-type"].startswith("application/problem+json")


@case("S3", "R-PAGES: / is the wrong-place page (200) for browsers; /rest/v1 and /rest/v1/ are 404 pages with links; API clients get a Problem")
def test_wrong_place(app):
    r = httpx.get(app.base + "/", headers={"Accept": "text/html"})
    assert r.status_code == 200 and "text/html" in r.headers["content-type"]
    for link in ["/auth/sign-in", "/account", "/rest/v1/openapi.json", "/websocket/v1/asyncapi.json"]:
        assert link in r.text
    for p in ["/rest/v1", "/rest/v1/"]:
        h = httpx.get(app.base + p, headers={"Accept": "text/html"})
        assert h.status_code == 404 and "text/html" in h.headers["content-type"] and "/auth/sign-in" in h.text
        j = httpx.get(app.base + p, headers={"Accept": "application/json"})
        assert j.status_code == 404 and j.headers["content-type"].startswith("application/problem+json")


@case("S3", "R-PAGES D7.5: the reserved back-channel logout route is not exposed (404)")
def test_backchannel_not_routed(app):
    assert httpx.post(app.base + "/auth/backchannel-logout").status_code == 404


@case("S3", "R-PAGES: no sign-up and no magic links: /auth/sign-up and /auth/magic do not exist")
def test_no_signup(app):
    for p in ["/auth/sign-up", "/auth/register", "/auth/magic"]:
        assert httpx.get(app.base + p, headers={"Accept": "text/html"}).status_code == 404


@case("S3", "R-OIDC D7.1.2: OIDC is off unless configured: its routes do not exist and readyz says disabled")
def test_oidc_off_by_default(app):
    assert app.browser().get("/auth/oidc/start?purpose=sign_in").status_code in (404, 400)
    assert httpx.get(app.base + "/readyz").json()["checks"]["oidc"] == "disabled"


@case("S3", "R-PAGES: static assets under /assets are served immutable-cached; an unknown asset is 404")
def test_assets(app):
    page = app.browser().get("/auth/sign-in").text
    import re
    m = re.search(r'(?:href|src)="(/assets/[^"]+)"', page)
    if m:
        r = httpx.get(app.base + m.group(1))
        assert r.status_code == 200 and "immutable" in r.headers["cache-control"]
    assert httpx.get(app.base + "/assets/nope.css").status_code == 404
