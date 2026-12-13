# core_wrappers

One package per language around `libcomb`. Each is a few hundred lines: load
the library, expose four calls, convert errors.

| Directory | Package | How it reaches the core |
|---|---|---|
| `python/` | pip wheel | `ctypes`, shared library bundled in platform wheels |
| `node/` | npm package | N-API addon written in Zig (core linked in), plus Bun/Deno FFI |
| `rust/` | crate | `extern "C"`, static link by default |
| `golang/` | Go module | cgo, static link by default |
| `wasm/` | npm package | the core compiled to `.wasm` with a small JS loader |
| `swift_ios/` | Swift package | XCFramework binary target |
| `kotlin_android/` | AAR | per-ABI `.so` with a JNI shim written in Zig |

## The contract every wrapper meets

**Surface.** The same four operations, named in the host language's style:

| Operation | Behaviour |
|---|---|
| `open(config)` | Takes the store config (a native map/object or a JSON string), returns a store. |
| `handle(request)` | One JSON-RPC message in. Returns the response, or the language's "nothing" value for a notification. |
| `close()` | Idempotent. Also wired to the language's scope/cleanup idiom. |
| `version()` / `abi_version()` | From the loaded library. |

Two optional helpers, each a few lines on top of `handle`: `list_tools()` and
`call_tool(name, arguments)`. Nothing else. No tool-specific methods, no
models of note types: tools change in the core, wrappers do not.

**No dependencies.** Only the host language's standard library and its FFI.

**Finding the library.** Wrappers that load at run time try, in order: an
explicit path argument, `COMB_LIBRARY_PATH`, the bundled copy, the system
loader. Wrappers that link at build time default to the bundled static
library and offer a documented switch to link a system `libcomb` instead.

**ABI check.** On load, compare `comb_abi_version()` with the version the
wrapper was written for. On mismatch fail with both versions and the library
path.

**Errors.** Non-zero return codes from the C API become the host language's
normal error type, carrying the code and its name from `comb.h`.

**Conformance.** Every wrapper runs `core/tests/conformance/` and passes all
of it.

**Scripts.** Build, test and publish scripts live in
`scripts/wrappers/<directory>/` (`build.sh`, `test.sh`, `publish.sh`), not in
the wrapper directory. They take the library from `dist/core/<target>/`,
which `scripts/build_core.sh` produces.

**Versions.** A wrapper's package version equals the core version in
`core/build.zig.zon`.
