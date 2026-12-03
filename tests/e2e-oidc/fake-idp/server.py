"""A small OpenID Connect identity provider for the tests that need tokens Authentik never issues:
an ID token with a signature of another key, an ID token of another issuer, and a discovery
document that stops answering. It logs everybody in as the same user at once, signs ID tokens
with RS256, and is steered by GET /control:

  mode=valid | wrong-signature | wrong-iss   the next ID tokens
  discovery=up | down                        whether the discovery document answers (503 when down)
  reset=1                                    the count of requests for the discovery document to 0

Every answer of /control is the state: {"mode", "discovery", "discovery_requests"}."""
import base64
import json
import os
import secrets
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlencode, urlparse

from cryptography.hazmat.primitives import hashes
from cryptography.hazmat.primitives.asymmetric import padding, rsa

ISSUER = os.environ["FAKE_IDP_ISSUER"].rstrip("/")
CLIENT_ID = os.environ.get("FAKE_IDP_CLIENT_ID", "wordpress")
KID = "fake-idp-key"
GOOD_KEY = rsa.generate_private_key(public_exponent=65537, key_size=2048)
OTHER_KEY = rsa.generate_private_key(public_exponent=65537, key_size=2048)

LOCK = threading.Lock()
STATE = {"mode": "valid", "discovery": "up", "discovery_requests": 0}
NONCES = {}


def b64(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode()


def b64_int(number: int) -> str:
    return b64(number.to_bytes((number.bit_length() + 7) // 8, "big"))


def jwks() -> dict:
    numbers = GOOD_KEY.public_key().public_numbers()
    return {"keys": [{"kty": "RSA", "use": "sig", "alg": "RS256", "kid": KID, "n": b64_int(numbers.n), "e": b64_int(numbers.e)}]}


def id_token(nonce: str, mode: str) -> str:
    now = int(time.time())
    claims = {
        "iss": "http://evil.example/" if mode == "wrong-iss" else ISSUER,
        "sub": "fake-subject",
        "aud": CLIENT_ID,
        "iat": now,
        "exp": now + 300,
        "preferred_username": "fake-user",
        "email": "fake-user@example.org",
        "email_verified": True,
        "name": "Fake User",
    }
    if nonce:
        claims["nonce"] = nonce
    header = {"alg": "RS256", "typ": "JWT", "kid": KID}
    signing_input = b64(json.dumps(header).encode()) + "." + b64(json.dumps(claims).encode())
    key = OTHER_KEY if mode == "wrong-signature" else GOOD_KEY
    signature = key.sign(signing_input.encode(), padding.PKCS1v15(), hashes.SHA256())
    return signing_input + "." + b64(signature)


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, format, *args):
        pass

    def send_json(self, status, body):
        data = json.dumps(body).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def send_redirect(self, location):
        self.send_response(302)
        self.send_header("Location", location)
        self.send_header("Content-Length", "0")
        self.end_headers()

    def do_GET(self):
        url = urlparse(self.path)
        query = {key: values[0] for key, values in parse_qs(url.query).items()}
        if url.path == "/.well-known/openid-configuration":
            with LOCK:
                STATE["discovery_requests"] += 1
                down = STATE["discovery"] == "down"
            if down:
                self.send_json(503, {"error": "discovery is down"})
                return
            self.send_json(200, {
                "issuer": ISSUER,
                "authorization_endpoint": ISSUER + "/authorize",
                "token_endpoint": ISSUER + "/token",
                "userinfo_endpoint": ISSUER + "/userinfo",
                "jwks_uri": ISSUER + "/jwks",
                "end_session_endpoint": ISSUER + "/logout",
                "id_token_signing_alg_values_supported": ["RS256"],
            })
        elif url.path == "/jwks":
            self.send_json(200, jwks())
        elif url.path == "/authorize":
            code = secrets.token_hex(8)
            with LOCK:
                NONCES[code] = query.get("nonce", "")
            target = query["redirect_uri"]
            self.send_redirect(target + ("&" if "?" in target else "?") + urlencode({"code": code, "state": query.get("state", "")}))
        elif url.path == "/userinfo":
            self.send_json(200, {"sub": "fake-subject", "preferred_username": "fake-user", "email": "fake-user@example.org",
                                 "email_verified": True, "name": "Fake User"})
        elif url.path == "/logout":
            self.send_json(200, {"logged_out": True})
        elif url.path == "/control":
            with LOCK:
                if query.get("mode") in ("valid", "wrong-signature", "wrong-iss"):
                    STATE["mode"] = query["mode"]
                if query.get("discovery") in ("up", "down"):
                    STATE["discovery"] = query["discovery"]
                if query.get("reset"):
                    STATE["discovery_requests"] = 0
                state = dict(STATE)
            self.send_json(200, state)
        else:
            self.send_json(404, {"error": "not found"})

    def do_POST(self):
        length = int(self.headers.get("Content-Length", "0"))
        form = {key: values[0] for key, values in parse_qs(self.rfile.read(length).decode()).items()}
        if urlparse(self.path).path != "/token":
            self.send_json(404, {"error": "not found"})
            return
        with LOCK:
            nonce = NONCES.pop(form.get("code", ""), None)
            mode = STATE["mode"]
        if nonce is None:
            self.send_json(400, {"error": "invalid_grant", "error_description": "unknown code"})
            return
        self.send_json(200, {"access_token": secrets.token_hex(16), "token_type": "Bearer", "expires_in": 3600,
                             "id_token": id_token(nonce, mode)})


ThreadingHTTPServer(("0.0.0.0", 8000), Handler).serve_forever()
