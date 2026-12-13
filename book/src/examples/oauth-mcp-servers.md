# OAuth MCP Servers

An MCP server over HTTP that does not answer without a valid OAuth access token. Use
one to let several people, or a client that signs in, reach your notes over a network.
For yourself on one machine, [stdio](simple-mcp-servers.md) needs none of this.

Authentication sits in the host program, in front of the engine. Comb has no notion of
users or tokens. The program decides who may do what, and then passes the message on.

## How it works

![A client gets a token from the identity provider and sends it with each message. The program checks it with the provider's public keys, and its scope picks a store.](../img/diagrams/oauth-mcp-server.png)

1. A client without a token gets a `401`. Its `WWW-Authenticate` header points to a
   small document, the *protected resource metadata*, which names the issuer.
2. The client sends the person there to sign in, and gets an access token.
3. It sends that token with every message.
4. The program checks the token with the issuer's public keys. It gets those now and
   then, not for every request.
5. The token's *scope* picks one of two stores. With `notes:read` it is a read-only
   store, which does not have the tools that write: the model does not see them, and
   calling one fails. With `notes:write` it is the other, which can read as well.

In OAuth's terms these programs are *resource servers*. They have no login page and
issue no tokens. That is the job of an identity provider, such as Auth0, Entra ID,
Keycloak or Okta.

They follow the authorization rules of MCP revision
[2025-11-25](https://modelcontextprotocol.io/specification/2025-11-25/basic/authorization),
the newest that the engine speaks.

## What is checked

| | Otherwise |
|---|---|
| The algorithm is RS256, whatever the token asks for | A token could say that it needs no signature |
| The signature matches a key the issuer publishes | Anyone could make a token |
| `iss` is the issuer | |
| `aud` is, or includes, this server's URL | A token given out for another service would work here, and that service could use it to read your notes |
| `exp` has not passed and `nbf` has, give or take 30 seconds | A leaked token would work forever |

| Status | When |
|---|---|
| 200, 202 | As in the [HTTP servers without authentication](simple-mcp-http-servers.md#what-it-does) |
| 401 | There is no token, or it is not valid. Then the header also says `error="invalid_token"` |
| 403 | The token has neither scope, with `error="insufficient_scope"`; or the request comes from a web page |
| 404, 405, 413, 415 | As in those servers, and 405 and 404 need no token |

The reason that a token was refused goes to the program's own log and not to the
client. The token itself is never logged.

## Run one

The programs are in `examples/oauth_mcp_servers/`, one directory per language. The
README beside each has the commands to build it. All take the same environment
variables:

| Variable | |
|---|---|
| `VAULT_PATH` | The folder of notes |
| `OAUTH_ISSUER` | Who issues the tokens, exactly as in their `iss` claim |
| `OAUTH_JWKS_URL` | Where the issuer publishes its public keys |
| `OAUTH_AUDIENCE` | This server's URL as clients know it. Must end in `/mcp` |
| `READ_ONLY` | `true` to refuse changes whatever the token says. The default is `false` |
| `PORT` | The default is 8080 |

To try one without an identity provider, start the test issuer. It needs Node:

```sh
node examples/oauth_mcp_servers/test_idp/idp.js
```

> **The test issuer protects nothing.** It gives a token with any claims to anyone who
> asks. Its keys are made when it starts and are gone when it stops.

Start a server, here the one for Go:

```sh
cd examples/oauth_mcp_servers/golang
VAULT_PATH=~/notes \
OAUTH_ISSUER=http://127.0.0.1:9000 \
OAUTH_JWKS_URL=http://127.0.0.1:9000/jwks.json \
OAUTH_AUDIENCE=http://127.0.0.1:8080/mcp \
./oauth-mcp-server
```

Get a token and ask something with it:

```sh
TOKEN=$(curl -s http://127.0.0.1:9000/token -d '{"scope":"notes:read"}')
curl http://127.0.0.1:8080/mcp \
  -H "Authorization: Bearer $TOKEN" \
  -H 'Content-Type: application/json' \
  -d '{"jsonrpc":"2.0","id":1,"method":"tools/list"}'
```

Or give it to Claude Code:

```sh
claude mcp add --transport http notes http://127.0.0.1:8080/mcp \
  --header "Authorization: Bearer $TOKEN"
```

Signing in from the client does not work with the test issuer, since there is nothing
to sign in to.

## The five versions

Every version has the same nine steps, numbered in the comments. Go, Node and WASM
need only what comes with the language. Python's standard library cannot check RSA
signatures, and Rust's has no cryptography, HTTP or JSON, so those two use libraries.
Do not write that part yourself.

### Python

```python
{{#include ../../../examples/oauth_mcp_servers/python/server.py}}
```

Python's documentation advises against `http.server` in production. To put this on the
internet, move the steps into a web framework, as in
[the version without authentication](simple-mcp-http-servers.md#python).

### Node

```js
{{#include ../../../examples/oauth_mcp_servers/node/server.js}}
```

### Rust

```rust,noplayground
{{#include ../../../examples/oauth_mcp_servers/rust/src/main.rs}}
```

`jsonwebtoken` checks `nbf` only if told to, and requires `iss` and `aud` only if they
are listed.

### Go

```go
{{#include ../../../examples/oauth_mcp_servers/golang/main.go}}
```

### WASM

The [WASM engine](../wrappers/wasm.md) keeps notes in memory, so this version is always
read-only. The worker is a standard `fetch` handler that checks signatures with
WebCrypto:

```js
{{#include ../../../examples/oauth_mcp_servers/wasm/worker.js}}
```

Beside it, `server.js` reads a folder and runs the worker in Node. On an edge runtime
you do not need that file. For Cloudflare Workers, put the settings in `wrangler.toml`,
and this replaces it:

```js
import { env } from "cloudflare:workers";
import { load } from "comb-wasm";
import wasm from "comb-wasm/comb.wasm";
import { createWorker } from "./worker.js";

const notes = [{ key: "hello.md", body: "# Hello\n", modified: 1700000000000000000 }];

export default createWorker(await load(wasm), notes, env);
```

## Use a real identity provider

With the provider:

- **Register the server** as an API, or resource. Its identifier is the server's URL,
  such as `https://notes.example/mcp`. This is `OAUTH_AUDIENCE`.
- **Add the scopes** `notes:read` and `notes:write`, and decide who gets which.
- **Have it issue JWT access tokens** signed with RS256. Some providers issue opaque
  tokens, which are not JWTs, unless an API is registered.
- **Let MCP clients sign in.** Either the provider lets them register themselves, or you
  register a client and give its ID to the people who use it.
- **Keep the lifetime of tokens short.** These servers do not ask the provider about
  each token, so a revoked one works until it expires.

On the server:

- **`OAUTH_ISSUER` and `OAUTH_JWKS_URL`** are `issuer` and `jwks_uri` in the document
  at `/.well-known/openid-configuration` under the provider's address. The issuer is
  compared exactly, so a slash at the end matters.
- **Put HTTPS in front.** The program listens on `127.0.0.1`. With
  [Caddy](https://caddyserver.com), this is all of the `Caddyfile`:

  ```
  notes.example {
  	reverse_proxy 127.0.0.1:8080
  }
  ```

In the code, depending on the provider:

- **Scopes.** The programs read the `scope` claim, a string with spaces. Some providers
  have `scp` instead, or a list. Change the end of step 4.
- **Several services on one issuer.** The audience check keeps their tokens apart only
  if each service has its own audience.
- **Several people.** Everyone with a token uses the same notes. To give each person
  their own, return the `sub` claim from step 4 as well, and pick the store by it.
- **Writing to someone who signed in with `notes:read` only.** They have to sign in
  again. The programs ask for all the scopes they know at the start, so that a client
  does not settle for less.

## Check them all

```sh
scripts/examples/oauth_mcp_servers.sh
```

This starts each version with the test issuer and sends it valid, wrong and forged
tokens. It checks that readers cannot write, and that the issuer can replace its keys.
It downloads the libraries for Python and Rust. A language that is not installed is
reported as skipped.
