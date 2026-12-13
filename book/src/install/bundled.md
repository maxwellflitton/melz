# Bundled Library

The default: install a wrapper package and the library comes with it. There is
nothing else to install and nothing to compile.

> Nothing is published to a package registry yet. Until it is, build the
> packages from a checkout: each wrapper's page shows how.

## Platforms with a prebuilt library

| System | Architectures | Needs |
|---|---|---|
| Linux, glibc | x86_64, arm64 | |
| Linux, musl | x86_64, arm64 | |
| macOS | x86_64, arm64 | macOS 15 or later |
| Windows (GNU ABI) | x86_64, arm64 | |
| iOS | arm64 device and simulator | iOS 18 or later |
| Android | arm64, x86_64 | API level 29 or later |

The Swift package also has an x86_64 simulator slice. On any other platform,
[build from source](from-source.md).

## What each package manager downloads

| Wrapper | You install | What holds the library |
|---|---|---|
| [Python](../wrappers/python.md) | `libcomb` from PyPI | pip picks the wheel for your platform, with the shared library in it. With no matching wheel it takes one with no library. |
| [Node, Bun, Deno](../wrappers/node.md) | `libcomb` from npm | one platform package, such as `libcomb-darwin-arm64`, with the Node addon and the shared library |
| [Rust](../wrappers/rust.md) | the `libcomb` crate | the crate, with a static library for every desktop target. Yours is linked into your program. |
| [Go](../wrappers/golang.md) | the Go module | the module's `lib/`, filled from a checkout by `scripts/wrappers/golang/build.sh`. It is linked into your program. |
| [Swift](../wrappers/swift-ios.md) | the Swift package | an XCFramework with static libraries, linked into your app |

The Kotlin and WASM packages are not ready; their pages will say what they
contain.

## Which copy was loaded

`version()` and `abi_version()`, in each language's spelling, report on the
library that was actually loaded. Load-time wrappers also stop with an error
that names the file when it cannot be loaded or has another ABI version.

To see the file:

- **Python.** This prints the file that would be loaded, or a bare name such as
  `libcomb.so` if the system loader would search for it. It is an internal
  function, for debugging only.

  ```sh
  python -c 'from comb._library import locate; print(locate())'
  ```

- **Node, Bun, Deno.** `npm ls` shows which platform package is installed.
  `COMB_LIBRARY_PATH` (Bun, Deno) or `COMB_ADDON_PATH` (Node), if set, is used
  in its place.
- **Rust.** The choice is made when you build. `cargo build -vv` prints it, in
  the line `cargo:rustc-env=COMB_LIBRARY=...`.
- **Go.** The default build links the library into the program. With
  `-tags comb_system`, `ldd your-program` (`otool -L` on macOS) shows which
  shared library it loads.
- **Swift.** The library is inside your app; there is only the one copy.

To use a different copy, see [System Library](system.md) and
[Build from Source](from-source.md).
