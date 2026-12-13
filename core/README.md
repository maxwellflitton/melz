# core

The engine, as a Zig package. Standard library only; `build.zig.zon` must
never gain a dependency.

| Path | What lives there |
|---|---|
| `src/storage/` | Storage interface (ptr + vtable), memory and disk backends |
| `src/codec/` | Note formats. Markdown is the only one in v1 |
| `src/operations/` | Vault model, link resolution, graph, queries, writes |
| `src/mcp/` | JSON-RPC 2.0 types and the MCP handler |
| `src/capi/` | C exports. Built as `libcomb.a` and the shared library |
| `include/comb.h` | Hand-written public header |
| `tests/conformance/` | Request/response cases every wrapper runs |
| `tests/fixtures/vaults/` | Small example vaults |

Layers only depend downwards: `mcp` → `operations` → `codec`, `storage`.
Nothing under `src/` except `capi/` knows about C, and nothing knows about
transports.

```sh
zig build test    # run all tests
zig build         # zig-out/lib/libcomb.{a,dylib|so}, zig-out/include/comb.h
```

The version lives in `build.zig.zon`. The C ABI version lives in `build.zig`
and `include/comb.h`; bump both together.
