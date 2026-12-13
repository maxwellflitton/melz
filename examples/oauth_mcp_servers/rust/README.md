# OAuth MCP server: Rust

[src/main.rs](src/main.rs) serves a folder of notes over HTTP to whoever has a valid
access token. Needs Cargo with Rust 1.88 or later, a C compiler, and Zig 0.17.1 to
build the library.

Rust's standard library has no HTTP, JSON or cryptography. These come from
[axum](https://docs.rs/axum), [serde_json](https://docs.rs/serde_json),
[jsonwebtoken](https://docs.rs/jsonwebtoken), and [ureq](https://docs.rs/ureq), which
fetches the issuer's keys.

## Run it

From this directory, build it:

```sh
../../../scripts/build_core.sh desktop && ../../../scripts/wrappers/rust/build.sh
cargo build --release
```

Start the [test issuer](../test_idp/idp.js) in another terminal:

```sh
node ../test_idp/idp.js
```

Then the server:

```sh
VAULT_PATH=~/notes \
OAUTH_ISSUER=http://127.0.0.1:9000 \
OAUTH_JWKS_URL=http://127.0.0.1:9000/jwks.json \
OAUTH_AUDIENCE=http://127.0.0.1:8080/mcp \
target/release/oauth-mcp-server
```

[The group's README](../README.md) explains the settings and how to connect.
