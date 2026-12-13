#!/usr/bin/env bash
# Build the host's libcomb and run `cargo test` against it, once for each way
# of linking. macOS and Linux only.
set -euo pipefail

root="$(cd "$(dirname "$0")/../../.." && pwd)"
crate="$root/core_wrappers/rust"
unset COMB_LIB_DIR COMB_LINK

host="$(rustc -vV | sed -n 's/^host: //p')"
case "$host" in
  *-apple-darwin)      target="${host%%-*}-macos" ;;
  *-unknown-linux-gnu) target="${host%%-*}-linux-gnu" ;;
  *-unknown-linux-musl) target="${host%%-*}-linux-musl" ;;
  *) echo "error: test.sh does not know the host $host" >&2; exit 1 ;;
esac

"$root/scripts/build_core.sh" native "$target"
"$root/scripts/wrappers/rust/build.sh" "$target"

cd "$crate"
lib="$root/dist/core/native/lib"

echo "== cargo test: bundled static library"
cargo test

echo "== cargo test: COMB_LIB_DIR, static"
COMB_LIB_DIR="$lib" cargo test

echo "== cargo test: COMB_LIB_DIR, COMB_LINK=dylib"
COMB_LIB_DIR="$lib" COMB_LINK=dylib \
  DYLD_LIBRARY_PATH="$lib" LD_LIBRARY_PATH="$lib" cargo test

echo "== cargo test: system feature"
RUSTFLAGS="-L native=$lib" RUSTDOCFLAGS="-L native=$lib" \
  DYLD_LIBRARY_PATH="$lib" LD_LIBRARY_PATH="$lib" cargo test --features system
