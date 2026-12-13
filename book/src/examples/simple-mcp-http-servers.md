# Simple MCP HTTP Servers

The [simple servers](simple-mcp-servers.md) again, over HTTP: the client connects
to a server that is already running, and several clients can share it. If all you
want is to serve your notes, [`comb-http`](../interfaces/http.md) does the same with
nothing to write. Start from one of these to add MCP to a web application you have,
or to build one around your notes.

> **There is no authentication.** These servers listen on your machine only, and any
> program on it can use them. Before you let other machines connect, see
> [Before others can connect](#before-others-can-connect).

The programs are in `examples/simple_mcp_http_servers/`, one directory per language:

| Language | HTTP |
|---|---|
| [Python](#python) | Flask, run by Waitress |
| [Node](#node) | Express |
| [Rust](#rust) | axum |
| [Go](#go) | `net/http`, from the standard library |
| [WASM](#wasm) | Hono, inside Node |

Comb itself needs no web framework, and any other would do.

## What it does

```sh
server --vault <path> [--read-only] [--port <port>]
```

There is one endpoint, `/mcp`. Every version takes the same six steps, numbered in
the comments:

1. Read the arguments, refusing any it does not know.
2. Open the store. All requests share it, and the engine handles one at a time.
3. Take each `POST` as one JSON-RPC message. Any other method is a `405`, which is
   how a client learns that there are no event streams.
4. Refuse requests from web pages, and anything that is not JSON.
5. Pass the body to `handle` and send back the answer. A notification has none, so it
   gets a `202` with no body.
6. Listen on `127.0.0.1`, which other machines cannot reach.

As over stdio, the program never looks inside a message. JSON-RPC errors are answers
like any other, with status 200.

| Status | When |
|---|---|
| 200 | The answer to a request |
| 202 | The message was a notification |
| 403 | The request has an `Origin`, so it comes from a web page |
| 404 | Any path but `/mcp` |
| 405 | Any method but `POST` |
| 413 | The message is larger than 16 MiB, the engine's own limit |
| 415 | The `Content-Type` is not `application/json` |

Two things are easy to leave out:

- **The `Origin` check.** Listening on `127.0.0.1` does not keep out web pages: a page
  you visit runs in your browser, on your machine. MCP requires servers to check this
  header. These refuse every request that has it, because MCP clients that are not
  web pages do not send it.
- **The size limit.** A message can hold a whole note. Express stops at 100 KB by
  default and axum at 2 MB, while Go and Hono have no limit.

## The five versions

The wrappers are not published yet, so each project file points at this repository.
The README beside each program has the commands to build and run it.

### Python

```python
{{#include ../../../examples/simple_mcp_http_servers/python/server.py}}
```

Waitress answers each request on a thread. [The wrapper](../wrappers/python.md) lets
other threads run while the engine works.

### Node

```js
{{#include ../../../examples/simple_mcp_http_servers/node/server.js}}
```

[The wrapper](../wrappers/node.md) is synchronous, so the server does nothing else
while the engine answers.

### Rust

```rust,noplayground
{{#include ../../../examples/simple_mcp_http_servers/rust/src/main.rs}}
```

[The store](../wrappers/rust.md) blocks, so each call runs on a thread that tokio
keeps for that.

### Go

```go
{{#include ../../../examples/simple_mcp_http_servers/golang/main.go}}
```

`net/http` runs each request in a goroutine, and [a store](../wrappers/golang.md) is
safe to use from several.

### WASM

The [WASM engine](../wrappers/wasm.md) has no disk backend. The program reads the
notes itself when it starts and gives the engine copies, so it is always read-only,
and edits to the files show up after a restart.

```js
{{#include ../../../examples/simple_mcp_http_servers/wasm/server.js}}
```

Only the parts that read the disk and listen on a port belong to Node. Hono's
`app.fetch` is the same function that an edge runtime calls, so the route can move to
one. There the notes come from somewhere else, and the `Origin` check is not enough:
anyone can reach it. The WASM page has
[a worker without a framework](../wrappers/wasm.md#in-an-edge-worker).

## Connect a client

Start the server first. Then, for Claude Code:

```sh
claude mcp add --transport http notes http://127.0.0.1:8080/mcp
```

`claude mcp list` shows whether it connected. Or ask it something yourself:

```sh
curl http://127.0.0.1:8080/mcp \
  -H 'Content-Type: application/json' \
  -d '{"jsonrpc":"2.0","id":1,"method":"tools/list"}'
```

## Before others can connect

Anyone who can reach the port can read the notes and, without `--read-only`, change
and delete them. So something has to check who is asking:

- For yourself, leave the server as it is and put a proxy with a secret token in
  front, as described for
  [`comb-http`](../interfaces/http.md#putting-it-behind-authentication).
- For several people, check tokens in the program, before step 5. See
  [OAuth MCP Servers](oauth-mcp-servers.md).

Both need HTTPS. These examples also leave out some of what `comb-http` does: they do
not check the `MCP-Protocol-Version` and `Accept` headers, and have no time limits
beyond those of their framework. The Go server has none.

## Check them all

```sh
scripts/examples/simple_mcp_http_servers.sh
```

This builds each version and sends all of them the same requests. The answers must be
those of `comb-stdio`, and the statuses those in the table above. It downloads the
frameworks. A language that is not installed is reported as skipped.
