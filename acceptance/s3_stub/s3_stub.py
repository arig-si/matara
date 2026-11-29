import hashlib
import hmac
import json
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import quote, unquote, urlparse

ACCESS_KEY = "GKacceptancekey"
SECRET_KEY = "acceptance-secret-access-key"
REGION = "garage"
BUCKET = "matara-acceptance"


class Bucket:
    def __init__(self):
        self.lock = threading.Lock()
        self.objects: dict[str, tuple[str, bytes]] = {}
        self.refused: list[str] = []

    def listing(self):
        with self.lock:
            return [{"key": k, "size": len(b), "content_type": ct, "sha256": hashlib.sha256(b).hexdigest()}
                    for k, (ct, b) in sorted(self.objects.items())]


def _hmac(key: bytes, msg: str) -> bytes:
    return hmac.new(key, msg.encode(), hashlib.sha256).digest()


def expected_signature(method, path, headers, signed, payload, amz_date, region=REGION, secret=SECRET_KEY):
    canonical_headers = "".join(f"{h}:{headers.get(h, '').strip()}\n" for h in signed)
    canonical = "\n".join([method, quote(path, safe="/-_.~"), "", canonical_headers, ";".join(signed), payload])
    scope = f"{amz_date[:8]}/{region}/s3/aws4_request"
    to_sign = "\n".join(["AWS4-HMAC-SHA256", amz_date, scope, hashlib.sha256(canonical.encode()).hexdigest()])
    k = _hmac(("AWS4" + secret).encode(), amz_date[:8])
    for part in (region, "s3", "aws4_request"):
        k = _hmac(k, part)
    return hmac.new(k, to_sign.encode(), hashlib.sha256).hexdigest()


def make_handler(bucket: Bucket):
    class H(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def log_message(self, *a):
            pass

        def reply(self, status, body=b"", ctype="application/xml"):
            self.send_response(status)
            self.send_header("Content-Type", ctype)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            if self.command != "HEAD":
                self.wfile.write(body)

        def refuse(self, status, why):
            with bucket.lock:
                bucket.refused.append(f"{self.command} {self.path}: {why}")
            self.reply(status, f"<Error><Code>{why}</Code></Error>".encode())

        def headers_lower(self):
            return {k.lower(): v for k, v in self.headers.items()}

        def authorized(self, payload):
            h = self.headers_lower()
            auth = h.get("authorization", "")
            if not auth.startswith("AWS4-HMAC-SHA256 "):
                return "MissingSignature"
            parts = dict(p.strip().split("=", 1) for p in auth[len("AWS4-HMAC-SHA256 "):].split(","))
            cred = parts.get("Credential", "").split("/")
            if len(cred) != 5 or cred[0] != ACCESS_KEY or cred[2] != REGION or cred[3:] != ["s3", "aws4_request"]:
                return "InvalidAccessKeyId"
            signed = parts.get("SignedHeaders", "").split(";")
            if not {"host", "x-amz-content-sha256", "x-amz-date"} <= set(signed):
                return "SignedHeadersIncomplete"
            amz_date = h.get("x-amz-date", "")
            if cred[1] != amz_date[:8]:
                return "BadCredentialDate"
            want = expected_signature(self.command, unquote(urlparse(self.path).path), h, signed, payload, amz_date)
            if not hmac.compare_digest(want, parts.get("Signature", "")):
                return "SignatureDoesNotMatch"
            return None

        def key(self):
            path = unquote(urlparse(self.path).path)
            b, _, k = path.lstrip("/").partition("/")
            return b, k

        def admin(self):
            if self.path == "/_admin/objects":
                self.reply(200, json.dumps(bucket.listing()).encode(), "application/json")
            elif self.path == "/_admin/refused":
                with bucket.lock:
                    self.reply(200, json.dumps(bucket.refused).encode(), "application/json")
            else:
                self.reply(404)

        def do_GET(self):
            if self.path.startswith("/_admin/"):
                return self.admin()
            self.read_object()

        def do_HEAD(self):
            self.read_object()

        def read_object(self):
            if why := self.authorized(self.headers_lower().get("x-amz-content-sha256", "")):
                return self.refuse(403, why)
            b, k = self.key()
            if b != BUCKET:
                return self.refuse(404, "NoSuchBucket")
            with bucket.lock:
                obj = bucket.objects.get(k)
            if obj is None:
                return self.reply(404, b"<Error><Code>NoSuchKey</Code></Error>")
            self.reply(200, obj[1], obj[0])

        def do_PUT(self):
            h = self.headers_lower()
            n = int(h.get("content-length", "-1"))
            if n < 0:
                return self.refuse(411, "MissingContentLength")
            body = self.rfile.read(n)
            if len(body) != n:
                return self.refuse(400, "IncompleteBody")
            payload = h.get("x-amz-content-sha256", "")
            if why := self.authorized(payload):
                return self.refuse(403, why)
            if hashlib.sha256(body).hexdigest() != payload:
                return self.refuse(400, "XAmzContentSHA256Mismatch")
            b, k = self.key()
            if b != BUCKET:
                return self.refuse(404, "NoSuchBucket")
            with bucket.lock:
                bucket.objects[k] = (h.get("content-type", "application/octet-stream"), body)
            self.reply(200)

    return H


def serve(port=0):
    bucket = Bucket()
    srv = ThreadingHTTPServer(("127.0.0.1", port), make_handler(bucket))
    base = f"http://127.0.0.1:{srv.server_address[1]}"
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    return bucket, srv, base


def env(base):
    return {"MATARA_STORAGE_ENDPOINT": base, "MATARA_STORAGE_REGION": REGION, "MATARA_STORAGE_BUCKET": BUCKET,
            "MATARA_STORAGE_ACCESS_KEY_ID": ACCESS_KEY, "MATARA_STORAGE_SECRET_ACCESS_KEY": SECRET_KEY}
