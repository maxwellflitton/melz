#!/usr/bin/env bash
# Fail if the core version, the ABI version or a wrapper's package version
# disagree.
#
#   scripts/release/check_versions.sh              # the tree agrees with itself
#   scripts/release/check_versions.sh --tag v1.2.3 # ... and with a release tag
set -euo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
tag=""
case "${1:-}" in
  "") ;;
  --tag) tag="${2:?--tag needs a value}" ;;
  *) echo "usage: $0 [--tag vX.Y.Z]" >&2; exit 2 ;;
esac

failed=false
# expect <what> <found> <wanted>
expect() {
  if [[ -n "$3" && "$2" == "$3" ]]; then
    echo "ok    $1: $2"
  else
    echo "error $1: '$2', expected '$3'" >&2
    failed=true
  fi
}
# The first match of a sed capture in a file, or nothing.
first() { sed -n "s/$1/\\1/p" "$2" | head -n 1; }

version="$(first '^ *\.version = "\(.*\)",$' "$root/core/build.zig.zon")"
expect "core/build.zig.zon version" "$version" "$version"
[[ -z "$tag" ]] || expect "release tag" "$tag" "v$version"

abi="$(first '^#define COMB_ABI_VERSION \([0-9]*\)u*$' "$root/core/include/comb.h")"
expect "comb.h COMB_ABI_VERSION" "$abi" "$abi"
expect "core/build.zig abi_version" \
  "$(first '^const abi_version: u32 = \([0-9]*\);$' "$root/core/build.zig")" "$abi"

wrappers="$root/core_wrappers"
if [[ -f "$wrappers/rust/Cargo.toml" ]]; then
  expect "rust Cargo.toml" "$(first '^version = "\(.*\)"$' "$wrappers/rust/Cargo.toml")" "$version"
fi
if [[ -f "$wrappers/rust/Cargo.lock" ]]; then
  expect "rust Cargo.lock" \
    "$(sed -n '/^name = "libcomb"$/{n;s/^version = "\(.*\)"$/\1/p;}' "$wrappers/rust/Cargo.lock")" "$version"
fi
# The Python build reads the core's version, and the npm build writes it in. A
# version typed into either file must still match.
for file in python/pyproject.toml node/package.json wasm/package.json kotlin_android/build.gradle.kts; do
  [[ -f "$wrappers/$file" ]] || continue
  case "$file" in
    *.json) found="$(first '^ *"version": *"\([^"]*\)".*' "$wrappers/$file")" ;;
    *)      found="$(first '^version *= *"\([^"]*\)".*' "$wrappers/$file")" ;;
  esac
  if [[ -n "$found" ]]; then
    expect "$file" "$found" "$version"
  else
    echo "ok    $file: no version of its own"
  fi
done
# Go has no package version; it carries a copy of the header.
if [[ -f "$wrappers/golang/comb.h" ]]; then
  expect "golang/comb.h COMB_ABI_VERSION" \
    "$(first '^#define COMB_ABI_VERSION \([0-9]*\)u*$' "$wrappers/golang/comb.h")" "$abi"
fi

$failed && exit 1
echo "versions agree"
