# Simple MCP HTTP server: Node

[server.js](server.js) serves a folder of notes over HTTP, with
[Express](https://expressjs.com). Needs Node 20.9 or later, and Zig 0.17.1 to build
the `libcomb` package.

## Run it

From this directory:

```sh
../../../scripts/wrappers/node/build.sh
npm install --install-links
node server.js --vault ~/notes
```

`--install-links` copies the packages. Without it npm makes links, and `libcomb`
cannot find the package with its binary.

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
