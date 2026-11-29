"""Harness self-tests (no Matara needed). Skipped unless MATARA_ACCEPTANCE_SELFTEST=1."""
import base64
import hashlib

import httpx
import jwt
import pytest

from oidc_stub.oidc_stub import serve
from support.pg import Postgres

pytestmark = pytest.mark.selftest


def login(base, nonce="n1", sub="alice"):
    v = "v" * 50
    cc = base64.urlsafe_b64encode(hashlib.sha256(v.encode()).digest()).rstrip(b"=").decode()
    r = httpx.get(base + "/authorize", params={"redirect_uri": "http://rp/cb", "state": "s", "nonce": nonce, "code_challenge": cc,
                  "code_challenge_method": "S256", "response_type": "code", "client_id": "matara", "login_hint": sub})
    code = httpx.URL(r.headers["location"]).params["code"]
    return httpx.post(base + "/token", data={"grant_type": "authorization_code", "code": code, "code_verifier": v}).json()


def verify(base, tok, aud="matara", iss=None):
    keys = {k["kid"]: jwt.PyJWK(k) for k in httpx.get(base + "/jwks").json()["keys"]}
    kid = jwt.get_unverified_header(tok)["kid"]
    return jwt.decode(tok, keys[kid].key, algorithms=["RS256"], audience=aud, issuer=iss or base)


@pytest.fixture
def prov():
    p, srv, base = serve()
    yield p, base
    srv.shutdown()


def test_postgres_starts_restarts():
    p = Postgres().start()
    try:
        url = p.create_db()
        assert "host=" in url
        p.restart()
        assert p.create_db() != url
    finally:
        p.destroy()


def test_flow_claims_and_discovery(prov):
    _, base = prov
    disco = httpx.get(base + "/.well-known/openid-configuration").json()
    assert disco["end_session_endpoint"] == base + "/logout" and disco["issuer"] == base
    t = login(base, sub="bob")
    c = verify(base, t["id_token"])
    assert c["nonce"] == "n1" and c["sub"] == "bob" and c["sid"] and t["refresh_token"]


def test_rotation_unpublished_key_and_cache(prov):
    p, base = prov
    kid0 = jwt.get_unverified_header(login(base)["id_token"])["kid"]
    httpx.post(base + "/_admin/rotate", json={"publish": False})
    t = login(base)["id_token"]
    kid1 = jwt.get_unverified_header(t)["kid"]
    assert kid0 != kid1
    assert {k["kid"] for k in httpx.get(base + "/jwks").json()["keys"]} == {kid0}  # new kid unknown until published
    httpx.post(base + "/_admin/publish", json={})
    assert {k["kid"] for k in httpx.get(base + "/jwks").json()["keys"]} == {kid0, kid1}
    httpx.post(base + "/_admin/rotate", json={"retire_old": True})
    assert len(httpx.get(base + "/jwks").json()["keys"]) == 1
    assert httpx.get(base + "/jwks").headers["cache-control"] == "public, max-age=300"
    assert httpx.get(base + "/_admin/state").json()["hits"]["jwks"] >= 3


def test_other_audience_issuer_and_null_claim(prov):
    _, base = prov
    httpx.post(base + "/_admin/next_token", json={"aud": "someone-else"})
    t = login(base)["id_token"]
    with pytest.raises(jwt.InvalidAudienceError):
        verify(base, t)
    httpx.post(base + "/_admin/next_token", json={"iss": "https://evil.example"})
    with pytest.raises(jwt.InvalidIssuerError):
        verify(base, login(base)["id_token"])
    httpx.post(base + "/_admin/next_token", json={"nonce": None})
    assert "nonce" not in jwt.decode(login(base)["id_token"], options={"verify_signature": False})


def test_refresh_refusal_and_end_session(prov):
    _, base = prov
    t = login(base)
    ok = httpx.post(base + "/token", data={"grant_type": "refresh_token", "refresh_token": t["refresh_token"]})
    assert ok.status_code == 200
    httpx.post(base + "/_admin/config", json={"refuse_refresh": True})
    assert httpx.post(base + "/token", data={"grant_type": "refresh_token", "refresh_token": t["refresh_token"]}).status_code == 400
    r = httpx.get(base + "/logout", params={"id_token_hint": "x", "post_logout_redirect_uri": "http://rp/out", "state": "z"})
    assert r.status_code == 302 and r.headers["location"] == "http://rp/out?state=z"
    assert httpx.get(base + "/_admin/state").json()["logout"][0]["id_token_hint"] == "x"
    httpx.post(base + "/_admin/config", json={"end_session": False})
    assert "end_session_endpoint" not in httpx.get(base + "/.well-known/openid-configuration").json()


def test_read_sse_survives_idle_gaps_and_heartbeats():
    import json as _json
    import threading
    import time
    from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

    from support.streams import events_of, read_sse

    class H(BaseHTTPRequestHandler):
        def log_message(self, *a):
            pass

        def do_GET(self):
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.end_headers()
            w = self.wfile
            w.write(b"retry: 3000\n\n")
            w.flush()
            time.sleep(1.2)
            w.write(b": heartbeat\n\n")
            w.flush()
            time.sleep(1.2)
            for i in (1, 2):
                w.write(f"event: history_event\nid: {i}\ndata: {_json.dumps({'seq': i})}\n\n".encode())
            w.flush()
            time.sleep(0.5)

    srv = ThreadingHTTPServer(("127.0.0.1", 0), H)
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    r, frames = read_sse(f"http://127.0.0.1:{srv.server_address[1]}", "/x", "t", want=2, timeout=10)
    srv.shutdown()
    assert [f["id"] for f in events_of(frames)] == ["1", "2"]
    assert any(f.get("comment") == "heartbeat" for f in frames) and any(f.get("retry") == "3000" for f in frames)
