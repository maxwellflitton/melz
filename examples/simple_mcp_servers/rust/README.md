# Simple MCP server: Rust

[src/main.rs](src/main.rs) serves a folder of notes over stdin and stdout. Needs
Cargo, and Zig 0.17.1 to build the library.

## Run it

From this directory:

```sh
../../../scripts/build_core.sh desktop && ../../../scripts/wrappers/rust/build.sh
cargo build --release
target/release/simple-mcp-server --vault ~/notes
```

Add `--read-only` to refuse changes. The program then waits for an MCP client on
stdin, so in a terminal it appears to do nothing.

## Add it to Claude Code

Use absolute paths:

```sh
claude mcp add notes -- /path/to/rust/target/release/simple-mcp-server --vault /path/to/notes
```
