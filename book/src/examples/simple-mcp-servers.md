# Simple MCP Servers

The smallest useful program with Comb: an MCP server that serves a folder of
notes over stdin and stdout, as [`comb-stdio`](../interfaces/stdio.md) does. If
all you want is to serve your notes, use that. Start from one of these when you
want the server inside a program of your own.

The programs are in `examples/simple_mcp_servers/`, one directory per language.
They use the language's wrapper and its standard library, and nothing else.

## What it does

```sh
server --vault <path> [--read-only]
```

Every version takes the same five steps, numbered in the comments:

1. Read the arguments, refusing any it does not know.
2. Open the store.
3. Log to stderr. stdout belongs to the protocol.
4. Read stdin a line at a time. Each line is one JSON-RPC message for `handle`.
5. Write the response and a newline. A notification has no response, so write
   nothing.

The loop never looks inside a message. The engine answers `initialize`, lists the
tools and runs them, and it answers mistakes too, so there is nothing here to
change when the tools do.

Two things are easy to get wrong in step 4:

- **Line length.** A message can hold a whole note. Go's `bufio.Scanner` stops at
  64 KiB by default.
- **What ends a line.** Only a newline does. Node's `readline` also splits at
  U+2028 and U+2029, which JSON allows inside a string.

## The five versions

The packages are not published yet, so each project file points at this
repository. The README beside each program has the commands to build and run it.

### Python

[The wrapper](../wrappers/python.md) takes the line as bytes.

```python
{{#include ../../../examples/simple_mcp_servers/python/server.py}}
```

### Node

```js
{{#include ../../../examples/simple_mcp_servers/node/server.js}}
```

[The wrapper](../wrappers/node.md) is a main package and one package per platform.
Until they are published, `package.json` has to list them all.

### Rust

[The crate](../wrappers/rust.md) has no JSON type, so the config is text.

```rust,noplayground
{{#include ../../../examples/simple_mcp_servers/rust/src/main.rs}}
```

### Go

```go
{{#include ../../../examples/simple_mcp_servers/golang/main.go}}
```

[The module](../wrappers/golang.md) needs cgo, and so a C compiler.

### WASM

The [WASM engine](../wrappers/wasm.md) has no disk backend. The program reads the notes itself when it
starts and gives the engine copies. That is why it is always read-only: a write
would change only the copy, and be lost on exit after the model was told that it
worked. Edits to the files show up after a restart.

```js
{{#include ../../../examples/simple_mcp_servers/wasm/server.js}}
```

## Connect a client

A client starts the server itself, so give it absolute paths. For Claude Code,
put the command that runs the program after `--`:

```sh
claude mcp add notes -- /path/to/simple-mcp-server --vault /path/to/notes
```

That is the Rust or Go version. The others need their interpreter:

```sh
claude mcp add notes -- /path/to/python/.venv/bin/python /path/to/python/server.py --vault /path/to/notes
claude mcp add notes -- node /path/to/node/server.js --vault /path/to/notes
claude mcp add notes -- node /path/to/wasm/server.js --vault /path/to/notes
```

`claude mcp list` then shows whether it connected. Add `--read-only` at the end to
keep the model from changing your notes.

For Claude Desktop, put the same command and arguments in its
[config file](../interfaces/stdio.md#add-it-to-claude-desktop).

## Check them all

```sh
scripts/examples/simple_mcp_servers.sh
```

This builds each version, sends all of them the same messages, and compares the
answers with those of `comb-stdio`. A language that is not installed is reported as
skipped.
