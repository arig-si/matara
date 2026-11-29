"""Slice switch, markers, and the fixtures that start Postgres, the OIDC stub and the Matara binary.

Every test carries ``@pytest.mark.slice("S<n>")`` and ``@pytest.mark.req("<domain.md/SPEC reference>")``.
A test runs only when its slice is switched on (README): env MATARA_ACCEPTANCE_SLICES (e.g. ``S0,S1`` or ``S0-S4`` or
``all``), else the file ``slices.txt`` next to this file. Skipped tests start nothing.
"""
import os
import re
from pathlib import Path

import pytest

from support import world
from support.client import ALL_SCOPES, Browser, Rest
from support.pg import Postgres
from support.proc import Matara

ALL = [f"S{i}" for i in range(15)]


def enabled_slices() -> set[str]:
    raw = os.environ.get("MATARA_ACCEPTANCE_SLICES")
    if raw is None:
        f = Path(__file__).with_name("slices.txt")
        raw = f.read_text() if f.exists() else ""
        raw = re.sub(r"#.*", "", raw)
    out: set[str] = set()
    for tok in re.split(r"[\s,]+", raw.strip()):
        if not tok:
            continue
        if tok.lower() == "all":
            out |= set(ALL)
        elif m := re.fullmatch(r"S(\d+)-S?(\d+)", tok):
            out |= {f"S{i}" for i in range(int(m[1]), int(m[2]) + 1)}
        elif tok in ALL:
            out.add(tok)
        else:
            raise pytest.UsageError(f"bad slice {tok!r} in MATARA_ACCEPTANCE_SLICES/slices.txt")
    return out


def pytest_collection_modifyitems(config, items):
    on = enabled_slices()
    selftest = os.environ.get("MATARA_ACCEPTANCE_SELFTEST") == "1"
    for item in items:
        if item.get_closest_marker("selftest"):
            if not selftest:
                item.add_marker(pytest.mark.skip(reason="harness selftest: set MATARA_ACCEPTANCE_SELFTEST=1"))
            continue
        sl, rq = item.get_closest_marker("slice"), item.get_closest_marker("req")
        if not sl or not rq or sl.args[0] not in ALL or not rq.args[0]:
            raise pytest.UsageError(f"{item.nodeid}: needs slice(S0..S14) and req(...) markers")
        if sl.args[0] not in on:
            item.add_marker(pytest.mark.skip(reason=f"slice {sl.args[0]} not switched on (see README)"))


@pytest.fixture(scope="session")
def pg():
    p = Postgres().start()
    yield p
    p.destroy()


class App:
    """A running Matara (+ optional OIDC stub) with helpers. Config comes from module attributes APP_ENV and OIDC."""

    OWNER = ("owner@example.test", "correct horse battery staple")

    def __init__(self, pg, env=None, oidc=None, s3=None):
        self.pg, self.oidc, self.s3 = pg, oidc, s3
        self.database_url = pg.create_db()
        e = {"MATARA_BOOTSTRAP_ADMIN_EMAIL": self.OWNER[0], "MATARA_BOOTSTRAP_ADMIN_PASSWORD": self.OWNER[1]}
        if oidc:
            e |= {"MATARA_OIDC_ISSUER": oidc[2], "MATARA_OIDC_CLIENT_ID": "matara", "MATARA_OIDC_CLIENT_SECRET": "secret"}
        if s3:
            from s3_stub.s3_stub import env as s3_env
            e |= s3_env(s3[2])
        self.env = {**e, **(env or {})}
        self.env = {k: (v.replace("{issuer}", oidc[2]) if isinstance(v, str) and oidc else v) for k, v in self.env.items()}
        self.matara = Matara(self.database_url, self.env)
        self.base = self.matara.base
        self._tokens: dict = {}
        self._users: dict = {}

    def start(self):
        self.matara.start()
        self.matara.wait_ready()
        return self

    @property
    def provider(self):  # the OIDC stub's Provider object (admin dials)
        return self.oidc[0]

    @property
    def issuer(self):
        return self.oidc[2]

    def admin_api(self, path, **body):  # stub admin dial
        import httpx
        return httpx.post(self.issuer + "/_admin/" + path, json=body)

    def stub_state(self):
        import httpx
        return httpx.get(self.issuer + "/_admin/state").json()

    def browser(self) -> Browser:
        return Browser(self.base)

    def owner_browser(self) -> Browser:
        """Signed-in Owner: by password (bootstrap email), or by OIDC when only the (iss, sub) bootstrap is configured."""
        b = self.browser()
        if self.env.get("MATARA_BOOTSTRAP_ADMIN_EMAIL"):
            assert b.sign_in(*self.OWNER).status_code == 303
        else:
            assert b.oidc_sign_in(self.issuer, self.env["MATARA_BOOTSTRAP_ADMIN_SUB"]).status_code == 303
        return b

    def rest(self, token=None) -> Rest:
        return Rest(self.base, token)

    @staticmethod
    def need_first_token():
        """The first API Token can only come from the account page (S3): without S3 a token-using test skips, not fails."""
        if "S3" not in enabled_slices():
            pytest.skip("needs S3 (first API Token via sign-in and the account page, BUILD-PLAN S3)")

    @property
    def admin(self) -> Rest:  # the Owner with every scope, via the account page (S3)
        self.need_first_token()
        if "owner" not in self._tokens:
            self._tokens["owner"] = Rest(self.base, self.owner_browser().create_token("owner-all", ALL_SCOPES))
        return self._tokens["owner"]

    def user(self, role, scopes=None) -> Rest:
        """A User of `role` with a personal token; created by the Owner over REST, token minted on the account page."""
        self.need_first_token()
        scopes = tuple(scopes or {"viewer": ["read"], "member": ["read", "work", "outcomes:write"], "admin": ALL_SCOPES}[role])
        key = (role, scopes)
        if key not in self._users:
            import uuid
            email, pw = f"{role}-{uuid.uuid4().hex[:6]}@example.test", "a long enough password 1"
            u = self.admin.ok(self.admin.post("/users", {"name": f"{role} user", "email": email, "role": role, "password": pw}), 201)
            b = self.browser()
            assert b.sign_in(email, pw).status_code == 303
            r = Rest(self.base, b.create_token(f"{role}-tok", scopes), role)
            r.user = u
            self._users[key] = r
        return self._users[key]

    def stop(self):
        self.matara.stop()


def _boot(request, pg, env_attr="APP_ENV", oidc_attr="OIDC"):
    mod = request.module
    want_oidc = getattr(mod, oidc_attr, False)
    oidc = None
    if want_oidc:
        from oidc_stub.oidc_stub import serve
        prov, srv, base = serve()
        oidc = (prov, srv, base)
    s3 = None
    if getattr(mod, "S3", False):
        from s3_stub.s3_stub import serve as serve_s3
        s3 = serve_s3()
    app = App(pg, getattr(mod, env_attr, {}), oidc, s3)
    return app, oidc


@pytest.fixture(scope="module")
def app(request, pg):
    """One Matara per test module, configured by the module's APP_ENV dict and OIDC flag (fresh database)."""
    a, oidc = _boot(request, pg)
    a.start()
    yield a
    a.stop()
    if oidc:
        oidc[1].shutdown()
    if a.s3:
        a.s3[1].shutdown()


@pytest.fixture
def boot(pg):
    """Factory for a Matara with its own environment; the process is NOT waited for: tests assert on boot success/failure."""
    made = []

    def _boot_one(env=None, database_url=None, drop=()):
        m = Matara(database_url or pg.create_db(), env)
        for k in drop:
            m.env.pop(k, None)
        made.append(m)
        return m.start(wait=False)

    yield _boot_one
    for m in made:
        m.stop()


@pytest.fixture
def floor(app):
    return world.make_floor(app)


@pytest.fixture
def member(app):
    return app.user("member")
