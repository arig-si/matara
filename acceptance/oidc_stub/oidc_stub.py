"""Controllable OIDC provider for the Matara acceptance suite (stdlib http.server + PyJWT; no Docker, no internet).

Provider endpoints: discovery, /authorize (auto-approves; ``login_hint`` picks the subject, default "alice"),
/token (authorization_code with PKCE, refresh_token), /jwks, /logout (end_session_endpoint), /userinfo.

Admin API (JSON POST unless noted), all under /_admin:
  rotate            {"retire_old": bool, "publish": bool=true}  new signing key; the old one stays in the JWKS
                    unless retire_old. publish=false signs with a key that is NOT yet in the JWKS (unknown kid).
  publish           add every unpublished key to the JWKS
  next_token        claim overrides for the next id_token only (aud, iss, azp, nonce, exp, iat, ... ; null removes a claim)
  claims            {"sub": "...", "claims": {...}} persistent extra claims for one subject (name, email, roles, ...)
  config            jwks_max_age, jwks_cache_control (raw header, null for none), issue_refresh, refuse_refresh,
                    rotate_refresh_token, discovery_issuer (override), end_session (bool), issuer_alias (iss in tokens)
  state (GET)       counters and the recorded requests: jwks hits, authorize/token/logout requests
  reset             clear overrides, recorded requests and refresh tokens
"""
import base64
import hashlib
import json
import secrets
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlencode, urlparse

import jwt
from cryptography.hazmat.primitives.asymmetric import rsa


class Provider:
    def __init__(self, client_id="matara", client_secret="secret"):
        self.client_id, self.client_secret = client_id, client_secret
        self.lock = threading.Lock()
        self.keys = []  # (kid, key, published)
        self.cfg = {}
        self.reset(full=True)
        self.rotate()

    def reset(self, full=False):
        self.codes, self.refresh, self.override, self.sub_claims = {}, {}, {}, {}
        self.authorize_log, self.token_log, self.logout_log = [], [], []
        self.hits = {"jwks": 0, "discovery": 0}
        self.cfg = {"jwks_max_age": 300, "jwks_cache_control": "default", "issue_refresh": True, "refuse_refresh": False,
                    "rotate_refresh_token": False, "discovery_issuer": None, "end_session": True, "issuer_alias": None}
        if not full:
            self.keys = self.keys[-1:] if self.keys else []
            self.keys = [(k, v, True) for k, v, _ in self.keys]

    def rotate(self, retire_old=False, publish=True):
        k = rsa.generate_private_key(public_exponent=65537, key_size=2048)
        kid = "k" + secrets.token_hex(4)
        if retire_old:
            self.keys = []
        self.keys.append((kid, k, publish))
        return kid

    def publish(self):
        self.keys = [(kid, k, True) for kid, k, _ in self.keys]

    def jwks(self):
        out = []
        for kid, k, published in self.keys:
            if published:
                j = json.loads(jwt.algorithms.RSAAlgorithm.to_jwk(k.public_key()))
                out.append({**j, "kid": kid, "use": "sig", "alg": "RS256"})
        return {"keys": out}

    def id_token(self, iss, sub, nonce):
        now = int(time.time())
        c = {"iss": self.cfg["issuer_alias"] or iss, "sub": sub, "aud": self.client_id, "iat": now, "exp": now + 300,
             "sid": "sid-" + sub, "name": sub.capitalize(), "email": f"{sub}@example.test"}
        if nonce:
            c["nonce"] = nonce
        c.update(self.sub_claims.get(sub, {}))
        c.update(self.override)
        self.override = {}
        c = {k: v for k, v in c.items() if v is not None}
        kid, k, _ = self.keys[-1]
        return jwt.encode(c, k, algorithm="RS256", headers={"kid": kid})


def make_handler(p: Provider, base):
    class H(BaseHTTPRequestHandler):
        def log_message(self, *a):
            pass

        def send(self, code, body, headers=None, ctype="application/json"):
            b = body if isinstance(body, bytes) else json.dumps(body).encode()
            self.send_response(code)
            self.send_header("Content-Type", ctype)
            self.send_header("Content-Length", str(len(b)))
            for k, v in (headers or {}).items():
                self.send_header(k, v)
            self.end_headers()
            self.wfile.write(b)

        def body(self):
            n = int(self.headers.get("Content-Length") or 0)
            raw = self.rfile.read(n).decode()
            if self.headers.get("Content-Type", "").startswith("application/json"):
                return json.loads(raw or "{}")
            return {k: v[0] for k, v in parse_qs(raw).items()}

        def do_GET(self):
            u = urlparse(self.path)
            q = {k: v[0] for k, v in parse_qs(u.query).items()}
            with p.lock:
                self._get(u, q)

        def _get(self, u, q):
            if u.path == "/.well-known/openid-configuration":
                p.hits["discovery"] += 1
                doc = {"issuer": p.cfg["discovery_issuer"] or base(), "authorization_endpoint": base() + "/authorize",
                       "token_endpoint": base() + "/token", "jwks_uri": base() + "/jwks", "userinfo_endpoint": base() + "/userinfo",
                       "response_types_supported": ["code"], "subject_types_supported": ["public"],
                       "id_token_signing_alg_values_supported": ["RS256"], "code_challenge_methods_supported": ["S256"],
                       "token_endpoint_auth_methods_supported": ["client_secret_basic", "client_secret_post"]}
                if p.cfg["end_session"]:
                    doc["end_session_endpoint"] = base() + "/logout"
                self.send(200, doc)
            elif u.path == "/jwks":
                p.hits["jwks"] += 1
                h = {}
                cc = p.cfg["jwks_cache_control"]
                if cc == "default":
                    h["Cache-Control"] = f"public, max-age={p.cfg['jwks_max_age']}"
                elif cc:
                    h["Cache-Control"] = cc
                self.send(200, p.jwks(), h)
            elif u.path == "/authorize":
                p.authorize_log.append(q)
                if "redirect_uri" not in q:
                    return self.send(400, {"error": "invalid_request"})
                code = secrets.token_urlsafe(16)
                p.codes[code] = {"sub": q.get("login_hint", "alice"), "nonce": q.get("nonce"), "cc": q.get("code_challenge"),
                                 "redirect_uri": q["redirect_uri"]}
                loc = q["redirect_uri"] + ("&" if "?" in q["redirect_uri"] else "?") + urlencode({"code": code, "state": q.get("state", "")})
                self.send(302, b"", {"Location": loc})
            elif u.path == "/logout":
                p.logout_log.append(q)
                loc = q.get("post_logout_redirect_uri")
                if loc:
                    self.send(302, b"", {"Location": loc + ("?state=" + q["state"] if "state" in q else "")})
                else:
                    self.send(200, b"signed out", ctype="text/plain")
            elif u.path == "/_admin/state":
                self.send(200, {"hits": p.hits, "authorize": p.authorize_log, "token": p.token_log, "logout": p.logout_log,
                                "kids": [[kid, pub] for kid, _, pub in p.keys], "cfg": p.cfg})
            else:
                self.send(404, {"error": "not_found"})

        def do_POST(self):
            u = urlparse(self.path)
            f = self.body()
            with p.lock:
                self._post(u, f)

        def _post(self, u, f):
            if u.path == "/token":
                p.token_log.append({"grant_type": f.get("grant_type"), "client_id": f.get("client_id"),
                                    "has_basic_auth": bool(self.headers.get("Authorization")), "redirect_uri": f.get("redirect_uri"),
                                    "has_code_verifier": bool(f.get("code_verifier"))})
                if f.get("grant_type") == "authorization_code":
                    c = p.codes.pop(f.get("code"), None)
                    if not c:
                        return self.send(400, {"error": "invalid_grant"})
                    if c["cc"]:
                        want = base64.urlsafe_b64encode(hashlib.sha256(f.get("code_verifier", "").encode()).digest()).rstrip(b"=").decode()
                        if want != c["cc"]:
                            return self.send(400, {"error": "invalid_grant", "error_description": "pkce"})
                    out = {"access_token": secrets.token_urlsafe(16), "token_type": "Bearer", "expires_in": 300,
                           "id_token": p.id_token(base(), c["sub"], c["nonce"])}
                    if p.cfg["issue_refresh"]:
                        r = secrets.token_urlsafe(16)
                        p.refresh[r] = c
                        out["refresh_token"] = r
                    self.send(200, out, {"Cache-Control": "no-store"})
                elif f.get("grant_type") == "refresh_token":
                    c = p.refresh.get(f.get("refresh_token"))
                    if not c or p.cfg["refuse_refresh"]:
                        return self.send(400, {"error": "invalid_grant"})
                    r = f["refresh_token"]
                    if p.cfg["rotate_refresh_token"]:
                        del p.refresh[r]
                        r = secrets.token_urlsafe(16)
                        p.refresh[r] = c
                    self.send(200, {"access_token": secrets.token_urlsafe(16), "token_type": "Bearer", "expires_in": 300,
                                    "id_token": p.id_token(base(), c["sub"], None), "refresh_token": r})
                else:
                    self.send(400, {"error": "unsupported_grant_type"})
            elif u.path == "/_admin/rotate":
                self.send(200, {"kid": p.rotate(bool(f.get("retire_old")), f.get("publish", True))})
            elif u.path == "/_admin/publish":
                p.publish()
                self.send(200, {})
            elif u.path == "/_admin/next_token":
                p.override = f
                self.send(200, {})
            elif u.path == "/_admin/claims":
                p.sub_claims[f["sub"]] = f["claims"]
                self.send(200, {})
            elif u.path == "/_admin/config":
                p.cfg.update(f)
                self.send(200, p.cfg)
            elif u.path == "/_admin/reset":
                p.reset()
                self.send(200, {})
            else:
                self.send(404, {"error": "not_found"})

    return H


def serve(port=0, **kw):
    p = Provider(**kw)
    holder = {}
    srv = ThreadingHTTPServer(("127.0.0.1", port), make_handler(p, lambda: holder["base"]))
    holder["base"] = f"http://127.0.0.1:{srv.server_address[1]}"
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    return p, srv, holder["base"]


if __name__ == "__main__":
    import sys

    _, _, b = serve(int(sys.argv[1]) if len(sys.argv) > 1 else 9400)
    print(b, flush=True)
    threading.Event().wait()
