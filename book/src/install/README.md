# Install Options

There are three ways to get `libcomb` onto a machine. Every wrapper supports
all three and looks for the library in the same order.

| Option | What you do | Use it when |
|---|---|---|
| [Bundled](bundled.md) | Install the wrapper package. The library is inside it. | Almost always. This is the default. |
| [System](system.md) | Install `libcomb` once, then install the wrapper without a bundled copy. | Several programs should share one library, or you package for a distribution. |
| [From source](from-source.md) | Build `libcomb` with Zig and point the wrapper at it. | Your platform has no prebuilt binary, or you are changing the core. |

## How a wrapper finds the library

Each wrapper tries these in order and uses the first that exists:

1. A path passed explicitly in code.
2. The `COMB_LIBRARY_PATH` environment variable (a path to the library file).
3. The copy bundled inside the wrapper package.
4. The system loader's normal search (`libcomb.so`, `libcomb.dylib`,
   `comb.dll`).

Wrappers that link statically (Rust, Go, Swift, Kotlin) make the same choice
at build time instead of at load time. Their pages say how.

## Version check

After loading, a wrapper calls `comb_abi_version()` and compares it with the
ABI version it was written for. On a mismatch it stops with an error that
names both versions and the path of the library it loaded. A wrapper never
runs against a library it does not understand.
