# simple_mcp_servers

The smallest useful MCP server around a folder of notes, once per language. Each
is one source file that does what `comb-stdio` does, in the same steps:

| Directory | Program | |
|---|---|---|
| [python/](python/) | `server.py` | |
| [node/](node/) | `server.js` | |
| [rust/](rust/) | `src/main.rs` | |
| [golang/](golang/) | `main.go` | |
| [wasm/](wasm/) | `server.js` | always read-only |

All take `--vault <path>` and an optional `--read-only`. Each directory's README
has the commands to run it.

```sh
scripts/examples/simple_mcp_servers.sh
```

checks every language that is installed against `comb-stdio`.
