# melz

Home of **Comb** (`libcomb`): an embedded engine for Obsidian-style linked
markdown notes, exposed through MCP. No server, no account, no network. Link
it into a process, point it at a store, and a model can read, write and
traverse the notes as a graph.

The MELZ note format ([proposal](MELZ-proposal.md)) is a later codec for the
same engine.

## Layout

```
core/            the engine, a Zig package with no dependencies
  src/storage/     storage interface, memory and disk backends
  src/codec/       note formats (markdown)
  src/operations/  notes, links, graph, queries, writes
  src/mcp/         JSON-RPC and the MCP handler
  src/capi/        C exports
  include/comb.h   public C header
  tests/           conformance cases and fixture vaults, shared by every wrapper
interfaces/      ready-made transports that import the core (stdio, http)
core_wrappers/   one package per language around the C library
examples/        runnable programs, one per wrapper language
book/            the guide (mdBook)
scripts/         build, test and deployment scripts
```

## Build and test

Needs Zig **0.17.1**. The book also needs mdBook **0.5.4** and Graphviz.

```sh
scripts/test.sh               # every Zig test
scripts/build_core.sh         # libcomb for this machine -> dist/core/native/
scripts/build_core.sh all     # every target -> dist/core/<target>/
scripts/serve_book.sh         # preview the guide
scripts/check.sh              # everything CI runs
```

## Status

Scaffold only. The build, the scripts, CI and the book skeleton work; the
engine is not written yet.
