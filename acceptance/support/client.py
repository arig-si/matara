"""HTTP helpers: a REST client (API Token only), a cookie-by-hand 'browser' for pages, and Problem checks."""
import re
import uuid

import httpx

TOKEN_RE = re.compile(r"mtr_[a-z2-7]{12}_[A-Za-z0-9_-]{43}")
CSRF_RE = re.compile(r"""name=["']csrf["'][^>]*value=["']([^"']+)["']|value=["']([^"']+)["'][^>]*name=["']csrf["']""")
ALL_SCOPES = ["read", "work", "outcomes:write", "floors:write", "admin"]


def problem_check(r: httpx.Response, status: int, code: str | None = None) -> dict:
    """Every error is an RFC 9457 Problem with a stable code."""
    assert r.status_code == status, f"{r.request.method} {r.request.url} -> {r.status_code} {r.text[:500]}"
    assert r.headers["content-type"].split(";")[0] == "application/problem+json", r.headers["content-type"]
    p = r.json()
    for f in ("type", "title", "status", "code", "detail", "instance"):
        assert f in p, f"Problem lacks {f}: {p}"
    assert p["status"] == status
    assert p["instance"] == r.request.url.path
    if code:
        assert p["code"] == code, p
    return p


def field_error(r: httpx.Response, pointer: str, sub_code: str | None = None, status: int = 422) -> dict:
    p = problem_check(r, status, "invalid_field")
    hits = [e for e in p.get("errors", []) if e["pointer"] == pointer]
    assert hits, f"no error for {pointer}: {p}"
    if sub_code:
        assert hits[0]["code"] == sub_code, hits
    return hits[0]


class Rest:
    """Client for /rest/v1 with a bearer token. Writes get a fresh Idempotency-Key unless key=False/explicit."""

    def __init__(self, base: str, token: str | None = None, name: str = ""):
        self.base, self.token, self.name = base, token, name
        self.c = httpx.Client(base_url=base + "/rest/v1", timeout=30)

    def headers(self, key=None, extra=None):
        h = {"Authorization": f"Bearer {self.token}"} if self.token else {}
        if key is not False:
            h["Idempotency-Key"] = key or str(uuid.uuid4())
        return {**h, **(extra or {})}

    def get(self, path, **params):
        h = self.headers(False)
        return self.c.get(path, params={k: v for k, v in params.items() if v is not None}, headers=h)

    def send(self, method, path, body=None, key=None, headers=None, content=None):
        kw = {"json": body} if content is None and body is not None else {}
        if content is not None:
            kw["content"] = content
        return self.c.request(method, path, headers=self.headers(key, headers), **kw)

    def post(self, path, body=None, key=None, **kw):
        return self.send("POST", path, {} if body is None else body, key, **kw)

    def put(self, path, body=None, key=None, **kw):
        return self.send("PUT", path, {} if body is None else body, key, **kw)

    def patch(self, path, body=None, key=None, **kw):
        return self.send("PATCH", path, body, key, **kw)

    def delete(self, path, key=None):
        return self.send("DELETE", path, None, key)

    def ok(self, r, status=200):
        assert r.status_code == status, f"{r.request.method} {r.request.url} -> {r.status_code} {r.text[:600]}"
        return r.json() if r.content else None

    def pages(self, path, limit=None, **params):
        """Walk a collection to the end; returns every item, asserting the page envelope."""
        out, after = [], None
        while True:
            body = self.ok(self.get(path, after=after, limit=limit, **params))
            assert set(body) >= {"data", "next_cursor"}
            out += body["data"]
            after = body["next_cursor"]
            if not after:
                return out


class Browser:
    """Cookie handling by hand: Matara's cookies are Secure and the suite speaks plain http (ADR-0012)."""

    def __init__(self, base: str):
        self.base = base
        self.cookies: dict[str, str] = {}
        self.c = httpx.Client(base_url=base, follow_redirects=False, timeout=30)

    def _absorb(self, r):
        for line in r.headers.get_list("set-cookie"):
            name, _, rest = line.partition("=")
            value = rest.split(";", 1)[0]
            if "max-age=0" in line.lower() or value == "":
                self.cookies.pop(name, None)
            else:
                self.cookies[name] = value
        return r

    def request(self, method, url, **kw):
        h = {"Accept": "text/html", **kw.pop("headers", {})}
        if self.cookies:
            h["Cookie"] = "; ".join(f"{k}={v}" for k, v in self.cookies.items())
        if method == "POST":
            h.setdefault("Origin", self.base)
        return self._absorb(self.c.request(method, url, headers=h, **kw))

    def get(self, url, **kw):
        return self.request("GET", url, **kw)

    def post(self, url, data=None, **kw):
        return self.request("POST", url, data=data, **kw)

    def csrf(self, html: str) -> str:
        m = CSRF_RE.search(html)
        assert m, f"no csrf field in page: {html[:400]}"
        return m.group(1) or m.group(2)

    def sign_in(self, email, password, return_to=None):
        page = self.get("/auth/sign-in" + (f"?return_to={return_to}" if return_to else ""))
        assert page.status_code == 200, page.text[:300]
        return self.post("/auth/sign-in", {"email": email, "password": password, "csrf": self.csrf(page.text),
                                           **({"return_to": return_to} if return_to else {})})

    def sign_out(self):
        page = self.get("/account")
        return self.post("/auth/sign-out", {"csrf": self.csrf(page.text)})

    def create_token(self, name="t", scopes=("read",), expires=None):
        """Account-page flow of SPEC §7.1: returns the secret shown once."""
        form = self.get("/account/tokens/new")
        assert form.status_code == 200, form.text[:300]
        data = {"name": name, "scopes": list(scopes), "csrf": self.csrf(form.text)}
        if expires:
            data["expires_at"] = expires
        r = self.post("/account/tokens", data)
        assert r.status_code == 200, f"{r.status_code} {r.text[:300]}"
        assert "no-store" in r.headers.get("cache-control", "")
        m = TOKEN_RE.search(r.text)
        assert m, "token secret not shown"
        return m.group(0)

    def oidc_sign_in(self, oidc_base, sub="alice", purpose="sign_in", follow_callback=True):
        """Drive start -> provider /authorize (auto-approve) -> callback by hand. Returns the callback response."""
        start = self.get(f"/auth/oidc/start?purpose={purpose}")
        assert start.status_code == 303, f"{start.status_code} {start.text[:300]}"
        loc = start.headers["location"]
        assert loc.startswith(oidc_base), loc
        auth = httpx.get(loc + f"&login_hint={sub}", follow_redirects=False)
        assert auth.status_code == 302, auth.text
        cb = auth.headers["location"]
        assert cb.startswith(self.base)
        return self.get(cb[len(self.base):]) if follow_callback else cb
