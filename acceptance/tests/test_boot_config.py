"""Boot, configuration from the environment, migrations, health and readiness, durability. SPEC §8, §5.6; domain §7.1."""
import httpx
import pytest

from support.client import problem_check
from support.pg import Postgres
from support.proc import SECRET_KEY, Matara
from support.marks import case


@case("S0", "R-HEALTH: GET /healthz is 200 {status: ok} without credentials")
def test_healthz(app):
    r = httpx.get(app.base + "/healthz")
    assert r.status_code == 200 and r.json() == {"status": "ok"}


@case("S0", "R-HEALTH R-MIGRATE: /readyz 200 with database+migrations ok and oidc disabled (OIDC off); migrations ran on boot")
def test_readyz_ready_oidc_disabled(app):
    r = httpx.get(app.base + "/readyz")
    assert r.status_code == 200
    assert r.json() == {"status": "ready", "checks": {"database": "ok", "migrations": "ok", "oidc": "disabled"}}


@case("S0", "R-HEALTH: /healthz and /readyz are public, reject other methods with a 405 Problem")
@pytest.mark.parametrize("path", ["/healthz", "/readyz"])
def test_health_wrong_method(app, path):
    r = httpx.post(app.base + path)
    problem_check(r, 405, "method_not_allowed")
    assert "GET" in r.headers["allow"]


@case("S0", "R-MIGRATE R-CONFIG: boots on an empty database, migrates, and boots again on the migrated database")
def test_migrations_on_boot_and_reboot(boot, pg):
    url = pg.create_db()
    m = boot(database_url=url)
    m.wait_healthy()
    m.wait_ready()
    m.stop()
    m2 = boot(database_url=url)  # the same database, already migrated
    m2.wait_healthy()
    m2.wait_ready()


@case("S0", "R-CONFIG: boot fails naming the variable when a REQUIRED variable is missing")
@pytest.mark.parametrize("var", ["MATARA_BASE_URL", "DATABASE_URL", "MATARA_SECRET_KEY"])
def test_missing_required_variable(boot, var):
    m = boot(drop=[var])
    assert m.exit_code() != 0
    assert var in m.output()


@case("S0", "R-CONFIG: invalid values stop boot with a message naming the variable and never printing the secret")
@pytest.mark.parametrize("var,value", [
    ("MATARA_SECRET_KEY", "c2hvcnQ="),
    ("MATARA_IDEMPOTENCY_TTL", "1h"),            # domain §3.4.4: at least 24 hours
    ("MATARA_MAX_BODY_BYTES", "1000"),           # domain §10: default at least 2 MiB, never configured below
    ("MATARA_SSE_HEARTBEAT_INTERVAL", "60s"),    # domain §9.1: at least every 30 s
    ("MATARA_DEFAULT_ROLE", "owner"),
    ("MATARA_SESSION_ABSOLUTE_TTL", "1m"),       # must be >= access TTL
    ("MATARA_LISTEN", "not-an-address"),
    ("MATARA_PASSWORD_MIN_LENGTH", "3"),
])
def test_invalid_value_refused(boot, var, value):
    m = boot({var: value})
    assert m.exit_code() != 0
    out = m.output()
    assert var in out
    assert SECRET_KEY not in out


@case("S0", "R-CONFIG D7.1: neither strategy on, OIDC issuer without client id/secret, half a bootstrap pair: boot refused")
@pytest.mark.parametrize("env,var", [
    ({"MATARA_AUTH_PASSWORD_ENABLED": "false"}, "MATARA_AUTH_PASSWORD_ENABLED"),
    ({"MATARA_OIDC_ISSUER": "http://127.0.0.1:1"}, "MATARA_OIDC_CLIENT_ID"),
    ({"MATARA_BOOTSTRAP_ADMIN_EMAIL": "a@example.test"}, "MATARA_BOOTSTRAP_ADMIN_PASSWORD"),
    ({"MATARA_BOOTSTRAP_ADMIN_ISSUER": "http://x"}, "MATARA_BOOTSTRAP_ADMIN_SUB"),
    ({"MATARA_OIDC_ROLE_MAP": "a=admin"}, "MATARA_OIDC_ROLE_CLAIM"),
    ({"MATARA_OIDC_ROLE_CLAIM": "roles", "MATARA_OIDC_ROLE_MAP": "a=owner", "MATARA_OIDC_ISSUER": "http://127.0.0.1:1",
      "MATARA_OIDC_CLIENT_ID": "c", "MATARA_OIDC_CLIENT_SECRET": "s"}, "MATARA_OIDC_ROLE_MAP"),
])
def test_inconsistent_config_refused(boot, env, var):
    m = boot(env)
    assert m.exit_code() != 0
    assert var in m.output()


@case("S0", "R-CONFIG: configuration is read from the environment only (listen address, base URL honoured; served documents carry the base URL)")
def test_base_url_in_documents(app):
    spec = httpx.get(app.base + "/rest/v1/openapi.json").json()
    assert spec["servers"][0]["url"] == app.base + "/rest/v1"
    asy = httpx.get(app.base + "/websocket/v1/asyncapi.json").json()
    assert app.base.split("://")[1] in str(asy["servers"])


@case("S0", "R-HEALTH R-DURABLE: readyz is 503 (Problem unavailable with checks) while Postgres is down, healthz stays 200, and Matara recovers when Postgres returns")
def test_postgres_outage_and_recovery():
    p = Postgres().start()
    try:
        m = Matara(p.create_db()).start()
        m.wait_ready()
        p.stop()
        r = httpx.get(m.base + "/readyz")
        body = problem_check(r, 503, "unavailable")
        assert body["checks"]["database"] != "ok"
        assert httpx.get(m.base + "/healthz").status_code == 200
        p.start()
        m.wait_ready(timeout=60)
        m.stop()
    finally:
        p.destroy()


@case("S3", "R-DURABLE: users, tokens and Sessions survive a restart of Matara; the same token works after")
def test_data_survives_matara_restart(app):
    admin = app.admin
    u = admin.ok(admin.post("/users", {"name": "Durable", "email": "durable@example.test", "role": "member"}), 201)
    b = app.owner_browser()
    app.matara.restart()
    assert admin.ok(admin.get(f"/users/{u['id']}"))["name"] == "Durable"
    assert b.get("/account").status_code == 200  # the Session made before the restart still works


@case("S3", "R-DURABLE: data survives a restart of Postgres, and Matara serves again afterwards")
def test_data_survives_postgres_restart(app):
    admin = app.admin
    u = admin.ok(admin.post("/users", {"name": "Durable2", "email": "durable2@example.test", "role": "viewer"}), 201)
    app.pg.restart()
    app.matara.wait_ready(timeout=60)
    assert admin.ok(admin.get(f"/users/{u['id']}"))["email"] == "durable2@example.test"
