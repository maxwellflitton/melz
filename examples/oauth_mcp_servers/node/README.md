# OAuth MCP server: Node

[server.js](server.js) serves a folder of notes over HTTP to whoever has a valid
access token. Needs Node 20.9 or later, and Zig 0.17.1 to build the `libcomb`
package. Everything else it uses is part of Node.

## Run it

From this directory, build it:

```sh
../../../scripts/wrappers/node/build.sh
npm install --install-links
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
node server.js
```

[The group's README](../README.md) explains the settings and how to connect.
