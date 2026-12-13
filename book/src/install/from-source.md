# Build from Source

For a platform with no prebuilt library, or to change the core.

## Install Zig 0.17.1

Download it from [ziglang.org/download](https://ziglang.org/download/), unpack
it and put the directory on `PATH`. Use this version exactly. Nothing else is
needed: Comb has no dependencies, and Zig cross-compiles without other
toolchains.

```sh
zig version    # 0.17.1
```

## Build

```sh
git clone https://github.com/maxwellflitton/melz
cd melz
scripts/build_core.sh                       # this machine
scripts/build_core.sh x86_64-linux-musl     # a named target
scripts/build_core.sh desktop               # or ios, android, all
```

Each target lands in `dist/core/<target>/`, and the build for this machine in
`dist/core/native/`:

```
include/comb.h
lib/libcomb.a                      static library
lib/libcomb.so or libcomb.dylib    shared library (none for iOS)
lib/pkgconfig/comb.pc
```

On Windows the files are `lib/comb_static.lib`, `bin/comb.dll` and
`lib/comb.lib`.

`scripts/build_interfaces.sh` builds `comb-stdio` into
`dist/interfaces/<target>/bin/`. `OPTIMIZE` picks Zig's optimise mode; the
default is `ReleaseSafe`.

A native build is for the machine it was made on. To give a library to someone
else, build for a named target.

## Point a wrapper at your build

Set `COMB_LIBRARY_PATH` to the shared library file:

```sh
export COMB_LIBRARY_PATH="$PWD/dist/core/native/lib/libcomb.dylib"   # macOS
export COMB_LIBRARY_PATH="$PWD/dist/core/native/lib/libcomb.so"      # Linux
```

Python, Bun and Deno read it when they load. The others differ:

| Wrapper | Use |
|---|---|
| Node | `COMB_ADDON_PATH`, a `.node` file you build: see the [Node](../wrappers/node.md) page |
| Rust | `COMB_LIB_DIR="$PWD/dist/core/native/lib"` |
| Go | `scripts/wrappers/golang/build.sh`, or `-tags comb_system` with `CGO_LDFLAGS` |
| Swift | `scripts/wrappers/swift_ios/build.sh`, on a Mac with Xcode |

## Or install it

```sh
scripts/install.sh --prefix "$HOME/.local"
```

See [System Library](system.md).
