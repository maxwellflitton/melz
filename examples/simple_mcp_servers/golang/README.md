# Simple MCP server: Go

[main.go](main.go) serves a folder of notes over stdin and stdout. Needs Go 1.22
or later, a C compiler for cgo, and Zig 0.17.1 to build the library.

## Run it

From this directory:

```sh
../../../scripts/wrappers/golang/build.sh
go build -o simple-mcp-server .
./simple-mcp-server --vault ~/notes
```

Add `--read-only` to refuse changes. The program then waits for an MCP client on
stdin, so in a terminal it appears to do nothing.

## Add it to Claude Code

Use absolute paths:

```sh
claude mcp add notes -- /path/to/golang/simple-mcp-server --vault /path/to/notes
```
