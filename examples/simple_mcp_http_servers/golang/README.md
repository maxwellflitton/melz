# Simple MCP HTTP server: Go

[main.go](main.go) serves a folder of notes over HTTP, with the standard library's
`net/http`. Needs Go 1.22 or later, a C compiler for cgo, and Zig 0.17.1 to build
the library.

## Run it

From this directory:

```sh
../../../scripts/wrappers/golang/build.sh
go build -o simple-mcp-http-server .
./simple-mcp-http-server --vault ~/notes
```

It listens on `http://127.0.0.1:8080/mcp`. `--port` picks another port, and
`--read-only` refuses changes.

> **There is no authentication.** Any program on this machine can use the server.
> Do not make it listen on other addresses without putting something in front that
> checks who is asking.

## Add it to Claude Code

While the server is running:

```sh
claude mcp add --transport http notes http://127.0.0.1:8080/mcp
```
