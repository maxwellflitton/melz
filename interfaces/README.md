# interfaces

Ready-made transports. Each is its own Zig package that imports the core as a
path dependency and only moves bytes: read a message, hand it to the core's
MCP handler, write the response.

| Directory | What it is |
|---|---|
| `stdio/` | `comb-stdio`: newline-delimited JSON-RPC over stdin/stdout |
| `http/` | Streamable HTTP server (later) |
