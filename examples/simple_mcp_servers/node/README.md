# Simple MCP server: Node

[server.js](server.js) serves a folder of notes over stdin and stdout. Needs Node
20.9 or later, and Zig 0.17.1 to build the package.

## Run it

From this directory:

```sh
../../../scripts/wrappers/node/build.sh
npm install --install-links
node server.js --vault ~/notes
```

`--install-links` copies the packages. Without it npm makes links, and `libcomb`
cannot find the package with its binary.

Add `--read-only` to refuse changes. The program then waits for an MCP client on
stdin, so in a terminal it appears to do nothing.

## Add it to Claude Code

Use absolute paths:

```sh
claude mcp add notes -- node /path/to/node/server.js --vault /path/to/notes
```
