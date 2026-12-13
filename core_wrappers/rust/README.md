# comb

The Rust wrapper of [Comb](https://github.com/maxwellflitton/melz), an embedded
engine for linked markdown notes, exposed through MCP. The package is
`libcomb`, the library is `comb`, and it has no dependencies.

```rust
let store = comb::Store::open(r#"{"backend":"disk","root":"/notes"}"#)?;
let tools: String = store.list_tools()?; // JSON text
let result: String = store.call_tool("get_note", r#"{"path":"a"}"#)?;
```

libcomb is linked statically. The guide's Rust page says how to link another
copy.

## Working on the crate

| Script | |
|---|---|
| `scripts/wrappers/rust/build.sh` | copies static libraries from `dist/core/` into `prebuilt/` |
| `scripts/wrappers/rust/test.sh` | builds the host's libcomb and runs `cargo test` in every link mode |
| `scripts/wrappers/rust/publish.sh` | packages the crate and reports its size; a dry run by default |

`cargo` commands run here need `prebuilt/` filled, or `COMB_LIB_DIR` set.
