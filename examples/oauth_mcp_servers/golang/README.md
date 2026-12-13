# OAuth MCP server: Go

[main.go](main.go) serves a folder of notes over HTTP to whoever has a valid access
token. Needs Go 1.22 or later, a C compiler for cgo, and Zig 0.17.1 to build the
library. Everything else it uses is in Go's standard library.

## Run it

From this directory, build it:

```sh
../../../scripts/wrappers/golang/build.sh
go build -o oauth-mcp-server .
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
./oauth-mcp-server
```

[The group's README](../README.md) explains the settings and how to connect.
