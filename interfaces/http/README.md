# interfaces/http

`comb-http`: serves a vault as an MCP server over streamable HTTP. How to run it
is in the book, under Interfaces, [HTTP](../../book/src/interfaces/http.md).

| File | |
|---|---|
| `src/Args.zig` | the command line |
| `src/message.zig` | one HTTP request in, one response out; no sockets |
| `src/server.zig` | sockets, concurrency and time limits |
