# oauth_mcp_servers

An MCP server over HTTP that does not answer without a valid OAuth access token, once
per language. The host program checks the token; the engine never sees it.

| Directory | Program | Needs, besides the wrapper |
|---|---|---|
| [python/](python/) | `server.py` | PyJWT |
| [node/](node/) | `server.js` | nothing |
| [rust/](rust/) | `src/main.rs` | axum, tokio, serde_json, jsonwebtoken, ureq |
| [golang/](golang/) | `main.go` | nothing |
| [wasm/](wasm/) | `worker.js`, and `server.js` to run it in Node | nothing; always read-only |
| [test_idp/](test_idp/) | `idp.js`, which issues tokens **for tests only** | nothing |

The dependencies are those of these examples only. The wrappers and the engine have
none.

## Settings

All of them take the same environment variables:

| Variable | |
|---|---|
| `VAULT_PATH` | The folder of notes |
| `OAUTH_ISSUER` | Who issues the tokens, exactly as in their `iss` claim |
| `OAUTH_JWKS_URL` | Where the issuer publishes its public keys |
| `OAUTH_AUDIENCE` | This server's URL as clients know it. Must end in `/mcp` |
| `READ_ONLY` | `true` to refuse changes whatever the token says. The default is `false` |
| `PORT` | The default is 8080 |

They listen on `127.0.0.1` only. For anyone else to connect, put a proxy in front that
adds HTTPS.

## Connect

With the test issuer and a server running, get a token and give it to a client:

```sh
TOKEN=$(curl -s http://127.0.0.1:9000/token -d '{"scope":"notes:read notes:write"}')
claude mcp add --transport http notes http://127.0.0.1:8080/mcp \
  --header "Authorization: Bearer $TOKEN"
```

The token is valid for an hour. `notes:read` lets its holder read the notes.
`notes:write` adds the tools that change them.

## Check them all

```sh
scripts/examples/oauth_mcp_servers.sh
```

sends every language that is installed valid, wrong and forged tokens. Needs Node for
the test issuer.

For a real identity provider, see the guide: `book/src/examples/oauth-mcp-servers.md`.
