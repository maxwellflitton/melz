# System Library

Install `libcomb` once and point programs at it.

## Install from a release tarball

A release has one archive per desktop platform, named
`comb-<version>-<target>.tar.gz` (`.zip` for Windows), and a `SHA256SUMS` file.
The targets are those of Zig, such as `aarch64-macos` or `x86_64-linux-gnu`.

> No release is published yet. To make the same archives from a checkout, run
> `scripts/release/package_core.sh`; they appear in `dist/release/`.

The installer is `scripts/install.sh`, in the repository. It needs `bash` and
takes an archive, a URL or a build:

```sh
# A downloaded archive
sudo scripts/install.sh comb-0.1.0-x86_64-linux-gnu.tar.gz

# Download, verify and install
sudo scripts/install.sh https://github.com/maxwellflitton/melz/releases/download/v0.1.0/comb-0.1.0-x86_64-linux-gnu.tar.gz

# A build of this checkout, without sudo, somewhere of your own
scripts/build_core.sh && scripts/build_interfaces.sh
scripts/install.sh --prefix "$HOME/.local"
```

The network is used only for a URL. A download must match its checksum: the one
you give with `--sha256`, or else the line for it in the `SHA256SUMS` beside it.
The second guards against a damaged download, not against someone who can change
both files.

## Where the files go

The prefix is `/usr/local` unless you give `--prefix`.

| File | Linux | macOS | Windows |
|---|---|---|---|
| Static library | `lib/libcomb.a` | `lib/libcomb.a` | `lib/comb_static.lib` |
| Shared library | `lib/libcomb.so` | `lib/libcomb.dylib` | `bin/comb.dll`, `lib/comb.lib` |
| Header | `include/comb.h` | `include/comb.h` | `include/comb.h` |
| pkg-config | `lib/pkgconfig/comb.pc` | `lib/pkgconfig/comb.pc` | `lib/pkgconfig/comb.pc` |
| stdio server | `bin/comb-stdio` | `bin/comb-stdio` | `bin/comb-stdio.exe` |

The installer also writes `share/comb/manifest`, a list of what it installed.

- **macOS.** The installer sets the library's install name to where it now is,
  so programs that link it need no rpath. This uses `install_name_tool` from the
  Xcode command line tools; without it, the installer says so and you link with
  `-Wl,-rpath,<prefix>/lib`.
- **Linux.** Run as root, the installer runs `ldconfig`. For a prefix the loader
  does not search, link with `-Wl,-rpath,<prefix>/lib` or set
  `LD_LIBRARY_PATH`.
- **Windows.** Put `<prefix>\bin` on `PATH`, so that `comb.dll` is found.

## Upgrade and remove

Installing the same version again replaces it. The installer refuses to replace
another version, or a file it did not install, unless you add `--force`.

```sh
sudo scripts/install.sh --uninstall          # or with the same --prefix
```

This removes the files in the manifest, and the directories the installer
created if they are now empty.

## Check it with C

```sh
pkg-config --modversion comb
cc notes.c $(pkg-config --cflags --libs comb) -o notes-demo
```

`notes.c` is the program on the [C](../wrappers/c.md) page. For a prefix that
pkg-config does not search, set `PKG_CONFIG_PATH=<prefix>/lib/pkgconfig`.

## Point a wrapper at it

| Wrapper | How |
|---|---|
| Python | `pip install --no-binary libcomb libcomb`, or set `COMB_LIBRARY_PATH` |
| Bun, Deno | leave out the platform package (`--omit=optional`), or set `COMB_LIBRARY_PATH` |
| Node | not possible: the engine is inside the addon. See the [Node](../wrappers/node.md) page. |
| Rust | the `system` feature, or `COMB_LIB_DIR` |
| Go | `go build -tags comb_system` |
| Swift, Kotlin | not supported: apps carry their own copy |
| C | pkg-config, as above |

`COMB_LIBRARY_PATH` is the path of the library file, such as
`/usr/local/lib/libcomb.so`. For a prefix other than `/usr/local`, set it, or
for Rust and Go say where to look:

```sh
RUSTFLAGS="-L native=$HOME/.local/lib" cargo build --features libcomb/system
CGO_LDFLAGS="-L$HOME/.local/lib" go build -tags comb_system
```

Whatever the wrapper, it checks the ABI version of what it loads and refuses one
it was not written for.
