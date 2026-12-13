# OAuth MCP server: Python

[server.py](server.py) serves a folder of notes over HTTP to whoever has a valid
access token. Needs Python 3.9.2 or later, and Zig 0.17.1 to build the `libcomb`
package.

Python's standard library cannot check RSA or ECDSA signatures, so
[PyJWT](https://pyjwt.readthedocs.io) checks the tokens. The HTTP server is the
standard library's.

## Run it

From this directory, build it:

```sh
../../../scripts/wrappers/python/build.sh
python3 -m venv .venv
.venv/bin/pip install "pyjwt[crypto]>=2.15,<3"
.venv/bin/pip install --no-index --find-links ../../../dist/wrappers/python libcomb
```

Start the [test issuer](../test_idp/idp.js) in another terminal:

```sh
node ../test_idp/idp.js
```

Then the server:

```sh
VAULT_PATH=~/notes \
OAUTH_ISSUER=http://127.0.0.1:9000 \
OAUTH_JWKS_URL=http://127.0.0.1:9000/jwks.json \
OAUTH_AUDIENCE=http://127.0.0.1:8080/mcp \
.venv/bin/python server.py
```

[The group's README](../README.md) explains the settings and how to connect.

> Python's documentation advises against `http.server` in production. Before you put
> this on the internet, move the same steps into a web framework, as in
> [the server without authentication](../../simple_mcp_http_servers/python/).
