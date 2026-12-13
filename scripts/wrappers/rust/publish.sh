#!/usr/bin/env bash
# Package the crate with every desktop library and report its size. This is a
# dry run unless --execute is given.
#
#   scripts/wrappers/rust/publish.sh              # dry run
#   scripts/wrappers/rust/publish.sh --execute    # publish to crates.io
set -euo pipefail

root="$(cd "$(dirname "$0")/../../.." && pwd)"
crate="$root/core_wrappers/rust"
# The most crates.io accepts, for the compressed .crate file.
limit=$((10 * 1024 * 1024))

case "${1:-}" in
  ""|--dry-run) execute=false ;;
  --execute)    execute=true ;;
  *) echo "usage: publish.sh [--dry-run | --execute]" >&2; exit 2 ;;
esac
unset COMB_LIB_DIR COMB_LINK

"$root/scripts/build_core.sh" desktop
rm -rf "$crate/prebuilt"
"$root/scripts/wrappers/rust/build.sh" desktop

cd "$crate"
# A dry run works on a tree with uncommitted changes; a release must not.
dirty=()
$execute || dirty=(--allow-dirty)
cargo package ${dirty[@]+"${dirty[@]}"}

name="$(sed -n 's/^name = "\(.*\)"$/\1/p' Cargo.toml | head -n 1)"
version="$(sed -n 's/^version = "\(.*\)"$/\1/p' Cargo.toml)"
package="${CARGO_TARGET_DIR:-target}/package/$name-$version.crate"
size=$(($(wc -c < "$package")))
echo "$package: $size bytes compressed; the crates.io limit is $limit"
if ((size > limit)); then
  echo "warning: too large for crates.io, which would refuse the upload" >&2
  if $execute; then exit 1; fi
fi

if $execute; then
  cargo publish
else
  cargo publish --dry-run --allow-dirty
fi
