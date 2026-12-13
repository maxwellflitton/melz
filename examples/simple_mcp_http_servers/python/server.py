"""An MCP server over HTTP that serves a folder of notes. No authentication."""

import argparse
import sys

import comb
from flask import Flask, Response, request
from waitress import create_server

# 1. Read the arguments. Unknown ones are refused, so that a misspelt
#    --read-only cannot leave the notes writable.
parser = argparse.ArgumentParser(allow_abbrev=False)
parser.add_argument("--vault", required=True)
parser.add_argument("--read-only", action="store_true")
parser.add_argument("--port", type=int, default=8080)
args = parser.parse_args()

# 2. Open the store. All requests share it.
store = comb.open({"backend": "disk", "root": args.vault, "read_only": args.read_only})

app = Flask(__name__)
app.config["MAX_CONTENT_LENGTH"] = 16 * 1024 * 1024  # the engine's own limit


# 3. Each POST to /mcp is one JSON-RPC message. Other methods get a 405, which
#    tells clients that there are no event streams.
@app.post("/mcp")
def mcp():
    # 4. Refuse web pages. Browsers send an Origin with every POST, and without
    #    this any page you visit could reach the server on your machine.
    if "Origin" in request.headers:
        return "", 403
    if request.mimetype != "application/json":
        return "", 415

    # 5. Answer with JSON, or with an empty 202 if it was a notification.
    response = store.handle(request.get_data())
    if response is None:
        return "", 202
    return Response(response, mimetype="application/json")


# 6. Listen on this machine only, because anyone who can connect can use the notes.
server = create_server(app, host="127.0.0.1", port=args.port)
print(f"listening on http://127.0.0.1:{args.port}/mcp", file=sys.stderr)
server.run()
