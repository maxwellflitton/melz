"""An MCP server over HTTP that serves a folder of notes to whoever has a valid
OAuth access token. It checks tokens; it does not issue them."""

import json
import os
import re
import socket
import sys
import threading
import time
from contextlib import suppress
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.request import urlopen

import comb
import jwt


# 1. Read the configuration from the environment.
def setting(name):
    return os.environ.get(name) or sys.exit(f"set {name}")


VAULT = setting("VAULT_PATH")
ISSUER = setting("OAUTH_ISSUER")  # exactly as in the tokens
JWKS_URL = setting("OAUTH_JWKS_URL")  # the issuer's public keys
AUDIENCE = setting("OAUTH_AUDIENCE")  # this server's URL, as clients know it
PORT = int(os.environ.get("PORT") or 8080)
READ_ONLY = os.environ.get("READ_ONLY") or "false"
if not AUDIENCE.endswith("/mcp"):
    sys.exit("OAUTH_AUDIENCE must end in /mcp")
if READ_ONLY not in ("true", "false"):
    sys.exit("READ_ONLY must be true or false")

METADATA_PATH = "/.well-known/oauth-protected-resource/mcp"
METADATA_URL = AUDIENCE[: -len("/mcp")] + METADATA_PATH
SCOPES = ["notes:read"] if READ_ONLY == "true" else ["notes:read", "notes:write"]
LEEWAY = 30  # seconds that the issuer's clock may differ from ours
MAX_MESSAGE = 16 * 1024 * 1024  # the engine's own limit

# 2. Open the same notes twice. The read-only store does not have the tools that
#    write, so which store a caller gets decides what they can do.
reader = comb.open({"backend": "disk", "root": VAULT, "read_only": True})
writer = reader if READ_ONLY == "true" else comb.open({"backend": "disk", "root": VAULT})

# 3. Get the issuer's keys when they are first needed, and again every ten minutes
#    or when a token names a key we do not have, because issuers replace them. Not
#    more than once in ten seconds, as anyone can send a token that names a key.
keys = {}
fetched = float("-inf")
keys_lock = threading.Lock()


def find_key(key_id):
    global keys, fetched
    with keys_lock:
        age = time.monotonic() - fetched
        if age > 600 or (age > 10 and key_id not in keys):
            try:
                keys = fetch_keys()
            except Exception as error:
                print(f"cannot get the keys: {error}", file=sys.stderr)
            fetched = time.monotonic()
        return keys.get(key_id)


def fetch_keys():
    with urlopen(JWKS_URL, timeout=5) as response:
        found = json.load(response)["keys"]
    return {
        key.get("kid"): jwt.PyJWK(key, "RS256")
        for key in found
        if key["kty"] == "RSA" and key.get("use", "sig") == "sig"
    }


# 4. Check a token, and return the scopes it grants. Raises if it is not valid.
def check_token(token):
    key = find_key(jwt.get_unverified_header(token).get("kid"))
    if key is None:
        raise jwt.InvalidTokenError("unknown key")
    claims = jwt.decode(
        token,
        key,
        # The algorithm is ours to choose, not the token's. A token could ask for "none".
        algorithms=["RS256"],
        issuer=ISSUER,
        # Without the audience check, a token that the same issuer gave out for another
        # service would work here too.
        audience=AUDIENCE,
        leeway=LEEWAY,
        options={"require": ["iss", "aud", "exp"]},
    )
    return claims.get("scope", "").split(" ")


class Handler(BaseHTTPRequestHandler):
    timeout = 30  # seconds that a client may be silent

    # 5. Say which issuer to get a token from. Anyone may read this.
    def do_GET(self):
        path = self.path.split("?")[0]
        if path == METADATA_PATH:
            metadata = {
                "resource": AUDIENCE,
                "authorization_servers": [ISSUER],
                "scopes_supported": SCOPES,
                "bearer_methods_supported": ["header"],
            }
            return self.answer(200, json.dumps(metadata))
        self.other_method()

    # 6. Each POST to /mcp is one JSON-RPC message. Other methods get a 405, which
    #    tells clients that there are no event streams.
    def other_method(self):
        if self.path.split("?")[0] != "/mcp":
            return self.answer(404)
        self.answer(405, Allow="POST")

    do_HEAD = do_PUT = do_DELETE = do_OPTIONS = do_PATCH = other_method

    def do_POST(self):
        if self.path.split("?")[0] != "/mcp":
            return self.answer(404)
        if "Origin" in self.headers:  # from a web page
            return self.answer(403)

        # 7. No message is read without a valid token. The scope picks the store.
        match = re.fullmatch(r"Bearer +(.+)", self.headers.get("Authorization", ""), re.IGNORECASE)
        if not match:
            return self.challenge(401)
        try:
            granted = check_token(match[1])
        except Exception as error:
            print(f"refused a token: {error}", file=sys.stderr)
            return self.challenge(401, "invalid_token")
        if "notes:write" in granted:
            store = writer
        elif "notes:read" in granted:
            store = reader
        else:
            return self.challenge(403, "insufficient_scope")

        # 8. Pass the message to the engine, which knows nothing of all this. Answer with
        #    JSON, or with an empty 202 if it was a notification.
        if self.headers.get_content_type() != "application/json":
            return self.answer(415)
        length = self.headers.get("Content-Length", "")
        if not length.isdecimal():
            return self.answer(411)  # http.server does not decode chunks
        if int(length) > MAX_MESSAGE:
            return self.answer(413)
        answer = store.handle(self.rfile.read(int(length)))
        if answer is None:
            return self.answer(202)
        self.answer(200, answer)

    def challenge(self, status, error=None):
        """Refuse, and tell the client where to find out how to get a token."""
        parameters = [f'resource_metadata="{METADATA_URL}"', f'scope="{" ".join(SCOPES)}"']
        if error:
            parameters.insert(0, f'error="{error}"')
        self.answer(status, **{"WWW-Authenticate": "Bearer " + ", ".join(parameters)})

    def answer(self, status, body="", **headers):
        body = body.encode() if isinstance(body, str) else body
        self.send_response(status)
        if body:
            self.send_header("Content-Type", "application/json")
        for name, value in headers.items():
            self.send_header(name, value)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_request(self, *_):
        """Logs nothing. The URL would be in it, where some clients put their token."""

    def finish(self):
        super().finish()
        # Let the client finish sending, or closing could destroy a refusal that it has
        # not read yet.
        with suppress(OSError):
            self.connection.shutdown(socket.SHUT_WR)
            while self.connection.recv(65536):
                pass


# 9. Listen on this machine only. Others connect through a proxy that adds HTTPS,
#    without which tokens could be read on the way.
server = ThreadingHTTPServer(("127.0.0.1", PORT), Handler)
print(f"listening on http://127.0.0.1:{PORT}/mcp", file=sys.stderr)
server.serve_forever()
