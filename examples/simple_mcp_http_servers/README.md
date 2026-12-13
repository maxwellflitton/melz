# simple_mcp_http_servers

An MCP server over HTTP around a folder of notes, once per language. Each is one
source file that does what `comb-http` does, in the same steps.

**None of them has authentication.** They listen on this machine only. For a server
that checks who is asking, see [../oauth_mcp_servers](../oauth_mcp_servers/).

| Directory | Program | HTTP |
|---|---|---|
| [python/](python/) | `server.py` | Flask, Waitress |
| [node/](node/) | `server.js` | Express |
| [rust/](rust/) | `src/main.rs` | axum |
| [golang/](golang/) | `main.go` | the standard library |
| [wasm/](wasm/) | `server.js` | Hono; always read-only |

The web frameworks are dependencies of these examples only. The wrappers and the
engine have none.

All take `--vault <path>`, and optionally `--read-only` and `--port <port>`. Each
directory's README has the commands to run it.

```sh
scripts/examples/simple_mcp_http_servers.sh
```

checks every language that is installed against `comb-stdio` and `comb-http`.
