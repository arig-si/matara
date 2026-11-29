"""OIDC next to the password strategy, switched on by configuration alone (domain §7.1.2, §7.2, §7.3.3-4, §7.4; ADR-0008)."""
import time
from urllib.parse import parse_qs, urlparse

import httpx
import pytest

from support.client import problem_check
from support.marks import case

OIDC = True
APP_ENV = {"MATARA_OIDC_DISPLAY_NAME": "Stub SSO", "MATARA_OIDC_ROLE_CLAIM": "roles",
           "MATARA_OIDC_ROLE_MAP": "staff=member,ops=admin", "MATARA_OIDC_JWKS_REFETCH_INTERVAL": "2s",
           "MATARA_SESSION_ACCESS_TTL": "3s", "MATARA_SESSION_ABSOLUTE_TTL": "1h"}


@pytest.fixture(autouse=True)
def _reset_stub(app):
    app.admin_api("reset")
    yield


def user_by_email(app, email):
    return [u for u in app.admin.pages("/users") if u["email"] == email]


def sub(prefix="u"):
    import uuid
    return f"{prefix}{uuid.uuid4().hex[:8]}"


def fail_page(r):
    assert r.status_code in (400, 401, 403) and "text/html" in r.headers["content-type"], f"{r.status_code} {r.text[:200]}"


@case("S4", "R-OIDC D7.1: with both strategies on, the sign-in page has the password form and the labelled OIDC button; readyz oidc ok")
def test_both_on(app):
    page = app.browser().get("/auth/sign-in")
    assert 'name="password"' in page.text and "Stub SSO" in page.text and "/auth/oidc/start" in page.text
    assert httpx.get(app.base + "/readyz").json()["checks"]["oidc"] == "ok"
    assert app.owner_browser().get("/account").status_code == 200  # password still works


@case("S4", "R-OIDC D7.2.1: start redirects to the provider with code flow, PKCE S256, state, nonce, scope, redirect_uri, client_id")
def test_start_redirect(app):
    r = app.browser().get("/auth/oidc/start?purpose=sign_in")
    assert r.status_code == 303
    u = urlparse(r.headers["location"])
    q = {k: v[0] for k, v in parse_qs(u.query).items()}
    assert f"{u.scheme}://{u.netloc}" == app.issuer and u.path == "/authorize"
    assert q["response_type"] == "code" and q["client_id"] == "matara" and q["code_challenge_method"] == "S256"
    assert len(q["state"]) >= 16 and len(q["nonce"]) >= 16 and len(q["code_challenge"]) >= 43
    assert q["redirect_uri"] == app.base + "/auth/oidc/callback" and "openid" in q["scope"].split()


@case("S4", "R-OIDC D7.2.1: PKCE verifier and client authentication reach the token endpoint")
def test_token_request(app):
    app.browser().oidc_sign_in(app.issuer, sub())
    t = [x for x in app.stub_state()["token"] if x["grant_type"] == "authorization_code"][-1]
    assert t["has_code_verifier"] and (t["has_basic_auth"] or t["client_id"] == "matara")


@case("S4", "R-KEY D7.2.4: first sign-in of an unknown (iss, sub) creates a just-in-time User from the claims with the default role (viewer)")
def test_jit_user(app):
    s = sub()
    b = app.browser()
    r = b.oidc_sign_in(app.issuer, s)
    assert r.status_code == 303 and b.get("/account").status_code == 200
    u = user_by_email(app, f"{s}@example.test")[0]
    assert u["name"] == s.capitalize() and u["role"] == "viewer" and u["has_password"] is False
    assert u["external_identities"][0]["issuer"] == app.issuer and u["external_identities"][0]["subject"] == s


@case("S4", "R-KEY D7.2.4: a second sign-in with the same (iss, sub) is the same User, even if name and email claims changed")
def test_same_identity_same_user(app):
    s = sub()
    app.browser().oidc_sign_in(app.issuer, s)
    before = user_by_email(app, f"{s}@example.test")[0]
    app.admin_api("claims", sub=s, claims={"name": "Renamed", "email": f"new-{s}@example.test"})
    app.browser().oidc_sign_in(app.issuer, s)
    assert len(user_by_email(app, f"new-{s}@example.test")) + len(user_by_email(app, f"{s}@example.test")) == 1
    got = app.admin.ok(app.admin.get(f"/users/{before['id']}"))
    assert got["external_identities"][0]["subject"] == s


@case("S4", "R-KEY D7.2.5: an OIDC identity whose email equals an existing User's is NOT linked to it: a new User is created")
def test_no_email_linking(app):
    s = sub("eve")
    app.admin_api("claims", sub=s, claims={"email": app.OWNER[0], "name": "Eve"})
    b = app.browser()
    assert b.oidc_sign_in(app.issuer, s).status_code == 303
    me_page = b.get("/account")
    assert me_page.status_code == 200 and "owner" not in me_page.text.lower().split("role")[-1][:80]
    owner = [u for u in app.admin.pages("/users") if u["email"] == app.OWNER[0]]
    assert len(owner) >= 2 or any(u["name"] == "Eve" and u["role"] == "viewer" for u in owner)
    real = [u for u in owner if u["role"] == "owner"]
    assert len(real) == 1 and real[0]["external_identities"] == []


@case("S4", "R-KEY D7.1: sign-in with a password is by the email on the User's Password Credential; an OIDC-only User has none and cannot")
def test_oidc_user_no_password(app):
    s = sub()
    app.browser().oidc_sign_in(app.issuer, s)
    assert app.browser().sign_in(f"{s}@example.test", "anything goes here 12").status_code == 401


@case("S4", "R-KEY D7.2.5 D1.3: a signed-in User links another identity by an OIDC sign-in from the Session; a User may have several")
def test_link_identity(app):
    s1, s2 = sub(), sub()
    b = app.browser()
    b.oidc_sign_in(app.issuer, s1)
    r = b.oidc_sign_in(app.issuer, s2, purpose="link")
    assert r.status_code in (200, 303)
    u = user_by_email(app, f"{s1}@example.test")[0]
    got = app.admin.ok(app.admin.get(f"/users/{u['id']}"))
    assert {i["subject"] for i in got["external_identities"]} == {s1, s2}
    assert s2 in b.get("/account").text
    b.oidc_sign_in(app.issuer, s2, purpose="link")  # already this User's: no-op
    assert len(app.admin.ok(app.admin.get(f"/users/{u['id']}"))["external_identities"]) == 2


@case("S4", "R-KEY D7.2.5: linking an identity that belongs to another User is refused (409 page); link needs a Session")
def test_link_conflict_and_session(app):
    s1, s2 = sub(), sub()
    app.browser().oidc_sign_in(app.issuer, s2)
    b = app.browser()
    b.oidc_sign_in(app.issuer, s1)
    r = b.oidc_sign_in(app.issuer, s2, purpose="link")
    assert r.status_code == 409 and "text/html" in r.headers["content-type"]
    anon = app.browser().get("/auth/oidc/start?purpose=link")
    assert anon.status_code in (303, 401, 403) and (anon.status_code != 303 or "/auth/sign-in" in anon.headers["location"])


@case("S4", "R-OIDC D7.2.3: ID tokens with wrong iss, wrong aud, azp mismatch, wrong nonce, expired, or unsigned-by-known-key are refused: no User, no Session")
@pytest.mark.parametrize("override", [
    {"iss": "https://evil.example"}, {"aud": "another-client"}, {"aud": ["matara", "other"], "azp": "other"},
    {"aud": ["matara", "other"], "azp": None}, {"nonce": "forged"}, {"nonce": None}, {"exp": 1000000000}, {"iat": 4102444800},
    {"sub": None},
])
def test_strict_claims(app, override):
    s = sub("bad")
    app.admin_api("next_token", **override)
    b = app.browser()
    r = b.oidc_sign_in(app.issuer, s)
    fail_page(r)
    assert b.get("/account").status_code == 303
    assert not user_by_email(app, f"{s}@example.test")


@case("S4", "R-OIDC D7.2.3: aud with several values is accepted when azp equals the client id")
def test_multi_aud_with_azp(app):
    s = sub()
    app.admin_api("next_token", aud=["matara", "other"], azp="matara")
    assert app.browser().oidc_sign_in(app.issuer, s).status_code == 303


@case("S4", "R-JWKS D7.2.2: a signature by a key that is not in the JWKS is refused; once published (and refetch allowed) it works")
def test_unknown_kid(app):
    s = sub()
    app.admin_api("rotate", publish=False)
    fail_page(app.browser().oidc_sign_in(app.issuer, s))
    app.admin_api("publish")
    time.sleep(2.2)  # refetch rate limit (MATARA_OIDC_JWKS_REFETCH_INTERVAL=2s)
    assert app.browser().oidc_sign_in(app.issuer, s).status_code == 303


@case("S4", "R-JWKS D7.2.2: key rotation: a token signed by a newly published key is accepted after one refetch; the JWKS is cached otherwise")
def test_key_rotation_and_cache(app):
    app.browser().oidc_sign_in(app.issuer, sub())  # primes the cache
    hits0 = app.stub_state()["hits"]["jwks"]
    app.browser().oidc_sign_in(app.issuer, sub())
    assert app.stub_state()["hits"]["jwks"] == hits0  # cached (Cache-Control max-age=300)
    time.sleep(2.2)
    app.admin_api("rotate")
    assert app.browser().oidc_sign_in(app.issuer, sub()).status_code == 303
    assert app.stub_state()["hits"]["jwks"] == hits0 + 1  # one refetch for the unknown kid
    app.admin_api("rotate", retire_old=True)
    time.sleep(2.2)
    assert app.browser().oidc_sign_in(app.issuer, sub()).status_code == 303


@case("S4", "R-JWKS D7.2.2: refetch for unknown kids is rate-limited (a flood of bad tokens does not hammer the provider)")
def test_refetch_rate_limited(app):
    app.browser().oidc_sign_in(app.issuer, sub())
    time.sleep(2.2)
    hits0 = app.stub_state()["hits"]["jwks"]
    app.admin_api("rotate", publish=False)
    for _ in range(6):
        fail_page(app.browser().oidc_sign_in(app.issuer, sub()))
    assert app.stub_state()["hits"]["jwks"] - hits0 <= 2
    app.admin_api("publish")
    app.admin_api("rotate", retire_old=True)
    time.sleep(2.2)  # leave the process-wide refetch window closed so later tests may see a new kid (ADR-0008)


@case("S4", "R-OIDC D7.2.1: callback replay, unknown state, missing attempt, and provider errors are 400-class error pages")
def test_callback_misuse(app):
    b = app.browser()
    cb = b.oidc_sign_in(app.issuer, sub(), follow_callback=False)
    path = cb[len(app.base):]
    assert b.get(path).status_code == 303
    fail_page(b.get(path))                                               # code and state already used (same browser, same cookies)
    fail_page(app.browser().get("/auth/oidc/callback?code=x&state=nope"))
    fail_page(app.browser().get("/auth/oidc/callback"))
    fail_page(app.browser().get("/auth/oidc/callback?error=access_denied&state=nope"))


@case("S4", "R-OIDC D7.4.2: role map from a claim sets the role at every sign-in; unmapped values fall back to the default role")
def test_role_map(app):
    s = sub()
    app.admin_api("claims", sub=s, claims={"roles": ["staff", "unknown"]})
    app.browser().oidc_sign_in(app.issuer, s)
    assert user_by_email(app, f"{s}@example.test")[0]["role"] == "member"
    app.admin_api("claims", sub=s, claims={"roles": ["staff", "ops"]})
    app.browser().oidc_sign_in(app.issuer, s)
    assert user_by_email(app, f"{s}@example.test")[0]["role"] == "admin"   # highest mapped role
    app.admin_api("claims", sub=s, claims={"roles": ["nothing"]})
    app.browser().oidc_sign_in(app.issuer, s)
    assert user_by_email(app, f"{s}@example.test")[0]["role"] == "viewer"  # default role


@case("S4", "R-OIDC D7.4.2: the role map never changes the Owner's role (Owner links an identity whose claims map to member, then signs in with it)")
def test_role_map_owner_untouched(app):
    s = sub("own")
    app.admin_api("claims", sub=s, claims={"roles": ["staff"], "email": "x@example.test"})
    b = app.owner_browser()
    assert b.oidc_sign_in(app.issuer, s, purpose="link").status_code in (200, 303)
    app.browser().oidc_sign_in(app.issuer, s)  # signs in as the Owner through the linked identity
    me = app.admin.ok(app.admin.get("/me"))
    assert me["role"] == "owner"
    assert len(app.admin.pages("/users", role="owner")) == 1


@case("S4", "R-OIDC D7.4.3: a role set in Matara is kept when the role map is configured only if the claim maps (map rules every sign-in)")
def test_role_set_in_matara_overridden_by_map(app):
    s = sub()
    app.admin_api("claims", sub=s, claims={"roles": ["staff"]})
    app.browser().oidc_sign_in(app.issuer, s)
    u = user_by_email(app, f"{s}@example.test")[0]
    app.admin.ok(app.admin.patch(f"/users/{u['id']}", {"role": "viewer"}))
    app.browser().oidc_sign_in(app.issuer, s)
    assert app.admin.ok(app.admin.get(f"/users/{u['id']}"))["role"] == "member"


@case("S4", "R-REFRESH D7.3.3: an expired access is refreshed by the provider's refresh grant, with the ID token re-validated; the Session continues")
def test_refresh_revalidates(app):
    b = app.browser()
    b.oidc_sign_in(app.issuer, sub())
    n0 = len([t for t in app.stub_state()["token"] if t["grant_type"] == "refresh_token"])
    time.sleep(3.5)
    assert b.get("/account").status_code == 200
    assert len([t for t in app.stub_state()["token"] if t["grant_type"] == "refresh_token"]) == n0 + 1


@case("S4", "R-REFRESH D7.3.3: if the provider refuses the refresh, the Session ends and the User must sign in again")
def test_refresh_refused_ends_session(app):
    b = app.browser()
    b.oidc_sign_in(app.issuer, sub())
    app.admin_api("config", refuse_refresh=True)
    time.sleep(3.5)
    r = b.get("/account")
    assert r.status_code == 303 and "/auth/sign-in" in r.headers["location"]
    app.admin_api("config", refuse_refresh=False)
    assert b.get("/account").status_code == 303


@case("S4", "R-REFRESH D7.3.3: no provider refresh token issued means the Session ends when access expires")
def test_no_refresh_token_ends_session(app):
    app.admin_api("config", issue_refresh=False)
    b = app.browser()
    b.oidc_sign_in(app.issuer, sub())
    assert b.get("/account").status_code == 200
    time.sleep(3.5)
    assert b.get("/account").status_code == 303


@case("S4", "R-REFRESH D7.2.3 D7.3.3: the ID token from the refresh is checked as strictly (wrong audience ends the Session)")
def test_refresh_token_claims_checked(app):
    b = app.browser()
    b.oidc_sign_in(app.issuer, sub())
    app.admin_api("next_token", aud="someone-else")
    time.sleep(3.5)
    assert b.get("/account").status_code == 303


@case("S4", "R-LOGOUT D7.3.4: signing out of an OIDC Session revokes it, then 303 to the provider's end_session_endpoint with id_token_hint, post_logout_redirect_uri and client_id")
def test_rp_initiated_logout(app):
    b = app.browser()
    b.oidc_sign_in(app.issuer, sub())
    r = b.sign_out()
    assert r.status_code == 303
    u = urlparse(r.headers["location"])
    q = {k: v[0] for k, v in parse_qs(u.query).items()}
    assert f"{u.scheme}://{u.netloc}{u.path}" == app.issuer + "/logout"
    assert q["id_token_hint"].count(".") == 2 and q["client_id"] == "matara"
    assert q["post_logout_redirect_uri"] == app.base + "/auth/signed-out"
    assert b.get("/account").status_code == 303   # Session revoked before the redirect


@case("S4", "R-LOGOUT D7.3.4: a provider without end_session_endpoint: sign-out goes to /auth/signed-out")
def test_logout_without_end_session(app):
    app.admin_api("config", end_session=False)
    app.matara.restart()  # discovery happens at boot
    b = app.browser()
    b.oidc_sign_in(app.issuer, sub())
    r = b.sign_out()
    assert r.status_code == 303 and r.headers["location"].endswith("/auth/signed-out")
    app.admin_api("config", end_session=True)
    app.matara.restart()


@case("S4", "R-LOGOUT D7.3.4: a password Session signing out never visits the provider")
def test_password_logout_stays_local(app):
    r = app.owner_browser().sign_out()
    assert r.headers["location"].endswith("/auth/signed-out")


@case("S4", "R-OIDC D7.2.2 R-HEALTH: discovery whose issuer differs from the configured one makes readyz 503 (oidc not ok); healthz stays 200")
def test_discovery_issuer_mismatch(app, boot):
    app.admin_api("config", discovery_issuer="https://other.example")
    m = boot({"MATARA_OIDC_ISSUER": app.issuer, "MATARA_OIDC_CLIENT_ID": "matara", "MATARA_OIDC_CLIENT_SECRET": "secret"})
    m.wait_healthy()
    time.sleep(2)
    r = httpx.get(m.base + "/readyz")
    p = problem_check(r, 503, "unavailable")
    assert p["checks"]["oidc"] != "ok"
    assert app.browser().get("/auth/sign-in").status_code == 200


@case("S4", "R-OIDC R-HEALTH: unreachable provider: Matara boots, readyz is 503 on the oidc check, password sign-in still works")
def test_provider_unreachable(boot):
    m = boot({"MATARA_OIDC_ISSUER": "http://127.0.0.1:9", "MATARA_OIDC_CLIENT_ID": "c", "MATARA_OIDC_CLIENT_SECRET": "s",
              "MATARA_BOOTSTRAP_ADMIN_EMAIL": "o@example.test", "MATARA_BOOTSTRAP_ADMIN_PASSWORD": "long enough password"})
    m.wait_healthy()
    assert httpx.get(m.base + "/readyz").status_code == 503
    from support.client import Browser
    assert Browser(m.base).sign_in("o@example.test", "long enough password").status_code == 303
