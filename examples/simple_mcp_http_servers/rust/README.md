# Simple MCP HTTP server: Rust

[src/main.rs](src/main.rs) serves a folder of notes over HTTP, with
[axum](https://docs.rs/axum). Needs Cargo, and Zig 0.17.1 to build the library.

## Run it

From this directory:

```sh
../../../scripts/build_core.sh desktop && ../../../scripts/wrappers/rust/build.sh
cargo build --release
target/release/simple-mcp-http-server --vault ~/notes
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
