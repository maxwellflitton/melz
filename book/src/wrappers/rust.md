# Rust

A safe API over `libcomb`, with no dependencies. The package is `libcomb` and
the library it gives you is `comb`.

## Install

The crate is not on crates.io yet. Build it from a checkout of the repository,
with the pinned Zig version:

```sh
scripts/build_core.sh aarch64-macos      # your Zig target
scripts/wrappers/rust/build.sh aarch64-macos
```

Then depend on it by path:

```toml
[dependencies]
libcomb = { path = "../melz/core_wrappers/rust" }
```

The static library is linked into your program, so there is nothing to install
where it runs. These targets have one:

| Rust target | Zig target |
|---|---|
| `x86_64-unknown-linux-gnu`, `aarch64-unknown-linux-gnu` | `*-linux-gnu` |
| `x86_64-unknown-linux-musl`, `aarch64-unknown-linux-musl` | `*-linux-musl` |
| `x86_64-apple-darwin`, `aarch64-apple-darwin` | `*-macos` |
| `x86_64-pc-windows-gnu`, `x86_64-pc-windows-gnullvm`, `aarch64-pc-windows-gnullvm` | `*-windows-gnu` |
| `aarch64-apple-ios`, `aarch64-apple-ios-sim` | `aarch64-ios`, `aarch64-ios-simulator` |
| `aarch64-linux-android`, `x86_64-linux-android` | `*-linux-android` |

`build.sh` bundles the desktop targets. For iOS or Android, run it and
`build_core.sh` with `ios` or `android`.

The MSVC Windows targets (`*-pc-windows-msvc`) have no bundled library. Use the
GNU target, or [bring your own library](#use-a-system-library-instead-of-the-bundled-one).

## Open a store

With no dependencies there is no JSON type: the config, requests, responses,
arguments and results are all JSON text.

```rust
fn main() -> Result<(), comb::Error> {
    let store = comb::Store::open(r#"{"backend":"disk","root":"notes"}"#)?;

    // One JSON-RPC message in, one response out. `None` for a notification.
    let reply: Option<String> =
        store.handle(r#"{"jsonrpc":"2.0","id":1,"method":"ping"}"#)?;
    println!("{reply:?}");
    println!("libcomb {} (ABI {})", comb::version(), comb::abi_version());
    Ok(())
} // The store closes when it is dropped. `store.close()` does it sooner.
```

The [config](../reference/c-api.md#store-config) is described with the C API.

A `Store` is `Send` and `Sync`. Share it behind an `Arc`; calls on one store run
one at a time. Calls block, so in an async program run them on a blocking
thread.

## List tools and call one

```rust
let tools: String = store.list_tools()?;
let result: String = store.call_tool("search", r#"{"query":"hello"}"#)?;
```

`list_tools` returns a JSON array. Each tool has `name`, `description` and
`inputSchema`. `call_tool` returns the tool result: `content`,
`structuredContent` and `isError`.

`call_tool` takes the arguments as one JSON object and refuses any other text,
so a model's arguments can be passed straight in: they cannot change which tool
runs.

## Wire it into a model's tool calling

Pair the crate with whichever JSON crate you already use. With `serde_json`:

```rust
use serde_json::{json, Value};

/// The tools, in the shape your model's API wants them.
fn tools(store: &comb::Store) -> Result<Vec<Value>, Box<dyn std::error::Error>> {
    let tools: Vec<Value> = serde_json::from_str(&store.list_tools()?)?;
    Ok(tools
        .iter()
        .map(|tool| {
            json!({
                "name": tool["name"],
                "description": tool["description"],
                "input_schema": tool["inputSchema"],
            })
        })
        .collect())
}

/// Runs a call the model made. Returns the text to give back to the model, and
/// whether it is an error.
fn run_tool(
    store: &comb::Store,
    name: &str,
    arguments: &Value,
) -> Result<(String, bool), Box<dyn std::error::Error>> {
    match store.call_tool(name, &arguments.to_string()) {
        Ok(result) => {
            let result: Value = serde_json::from_str(&result)?;
            let text = result["content"][0]["text"].as_str().unwrap_or("");
            Ok((text.to_owned(), result["isError"] == true))
        }
        // The model asked for a tool that does not exist.
        Err(comb::Error::Rpc(error)) => Ok((error, true)),
        Err(error) => Err(error.into()),
    }
}
```

1. Pass `tools(&store)` to the model. `input_schema` is one API's name for the
   schema; use yours.
2. When the model calls a tool, give its name and arguments to `run_tool`.
3. Return the text to the model, marked as an error if it is one. The text then
   says what to correct.

Open the store with `"read_only": true` to hide the tools that write.

## Use a system library instead of the bundled one

`build.rs` takes the first of these that applies:

| | Links |
|---|---|
| `COMB_LIB_DIR=/path/to/lib` | the library in that directory. The path must be absolute. `COMB_LINK` picks `static` (default) or `dylib` |
| the `system` feature | `-lcomb`, wherever the linker finds it |
| neither | the bundled static library |

```sh
COMB_LIB_DIR="$PWD/dist/core/native/lib" cargo build
```

```toml
libcomb = { path = "../melz/core_wrappers/rust", features = ["system"] }
```

With a shared library (`dylib` or `system`), the program must also find it when
it runs: install it where the system loader looks, set `LD_LIBRARY_PATH`
(`DYLD_LIBRARY_PATH` on macOS), or give your own binary an rpath.

For a `system` library in an unusual place, add its directory with
`RUSTFLAGS="-L native=/path/to/lib"`.

The first store opened checks the library's ABI version, and fails with
`Error::AbiMismatch` if the crate was written for another one.

## Errors

Functions return `comb::Error`, which implements `std::error::Error`.

| Variant | When |
|---|---|
| `Library { code, name, message }` | a call into libcomb failed; `code` and `name` are those of [comb.h](../reference/c-api.md#return-codes) |
| `AbiMismatch { expected, found, library }` | the linked library has another ABI |
| `Rpc(json)` | `list_tools` or `call_tool` got a JSON-RPC error, such as for an unknown tool |

```rust
match comb::Store::open(r#"{"backend":"disk","root":"/missing"}"#) {
    Ok(_) => {}
    // COMB_ERR_ROOT_NOT_FOUND (4): root does not exist: /missing
    Err(error) => eprintln!("{error}"),
}
```

Two things are not errors. `handle` answers a bad message with a JSON-RPC error
in the response, and a tool that cannot do its work returns a result with
`isError`.
