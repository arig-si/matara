"""OIDC alone, first Owner by (iss, sub) from configuration (domain §7.1, §7.6.1)."""
import httpx

from support.client import Rest
from support.marks import case

OIDC = True
APP_ENV = {"MATARA_AUTH_PASSWORD_ENABLED": "false", "MATARA_BOOTSTRAP_ADMIN_EMAIL": None, "MATARA_BOOTSTRAP_ADMIN_PASSWORD": None,
           "MATARA_BOOTSTRAP_ADMIN_ISSUER": "{issuer}", "MATARA_BOOTSTRAP_ADMIN_SUB": "root"}


@case("S4", "R-OIDC R-PW D7.1: with password off, the page has only the OIDC button and POST /auth/sign-in is 404")
def test_password_off(app):
    page = app.browser().get("/auth/sign-in")
    assert page.status_code == 200 and 'name="password"' not in page.text and "/auth/oidc/start" in page.text
    assert app.browser().post("/auth/sign-in", {"email": "a@b.test", "password": "x" * 14, "csrf": "x"}).status_code == 404


@case("S4", "R-OWNER D7.6.1: the first OIDC sign-in with the configured (iss, sub) makes that User the Owner")
def test_bootstrap_owner_by_identity(app):
    b = app.browser()
    assert b.oidc_sign_in(app.issuer, "root").status_code == 303
    tok = Rest(app.base, b.create_token("root-all", ["read", "admin"]))
    assert tok.ok(tok.get("/me"))["role"] == "owner"


@case("S4", "R-OWNER D7.6.3: once an Owner exists the bootstrap is ignored and never creates a second Owner")
def test_bootstrap_only_once(app):
    app.owner_browser()
    again = app.browser()
    again.oidc_sign_in(app.issuer, "root")
    other = app.browser()
    other.oidc_sign_in(app.issuer, "someone-else")
    assert len(app.admin.pages("/users", role="owner")) == 1
    assert [x["role"] for x in app.admin.pages("/users") if x["email"] == "someone-else@example.test"] == ["viewer"]


@case("S4", "R-OWNER D7.6.1: another subject does not become Owner; it is a just-in-time viewer")
def test_bootstrap_requires_exact_identity(app):
    app.browser().oidc_sign_in(app.issuer, "not-root")
    u = [x for x in app.admin.pages("/users") if x["email"] == "not-root@example.test"][0]
    assert u["role"] == "viewer"


@case("S4", "R-PW R-OIDC: with password off, the Owner's bootstrap password is not a credential: nothing in the DB lets /auth/sign-in work")
def test_no_password_route(app):
    assert httpx.get(app.base + "/auth/sign-in").status_code == 200
    assert httpx.post(app.base + "/auth/sign-in", data={"email": "owner@example.test", "password": "correct horse battery staple"}).status_code == 404
