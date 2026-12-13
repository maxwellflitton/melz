# Simple MCP HTTP server: WASM

[server.js](server.js) serves a folder of notes over HTTP, with the engine as
WebAssembly inside Node and [Hono](https://hono.dev) in front. Needs Node 22.12 or
later, and Zig 0.17.1 to build the `comb-wasm` package.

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

It listens on `http://127.0.0.1:8080/mcp`. `--port` picks another port.

> **There is no authentication.** Any program on this machine can use the server.
> Do not make it listen on other addresses without putting something in front that
> checks who is asking.

## Add it to Claude Code

While the server is running:

```sh
claude mcp add --transport http notes http://127.0.0.1:8080/mcp
```
