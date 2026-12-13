# Simple MCP server: WASM

[server.js](server.js) serves a folder of notes over stdin and stdout, with the
engine as WebAssembly inside Node. Needs Node 20.16 or later, and Zig 0.17.1 to
build the package.

The engine cannot reach the disk, so the program reads the notes when it starts
and serves those copies. It is always read-only, and does not see later changes to
the files until you restart it. To serve a folder from Node, use
[../node](../node/) instead.

## Run it

From this directory:

```sh
../../../scripts/wrappers/wasm/build.sh
npm install --install-links
node server.js --vault ~/notes
```

The program then waits for an MCP client on stdin, so in a terminal it appears to
do nothing.

## Add it to Claude Code

Use absolute paths:

```sh
claude mcp add notes -- node /path/to/wasm/server.js --vault /path/to/notes
```
