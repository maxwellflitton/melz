#!/usr/bin/env bash
# Copy what the release archives and the wrapper builds made into one directory,
# to be attached to a release. Run after package_core.sh and
# run_wrappers.sh build. The XCFramework is zipped by the macOS job instead.
#
#   scripts/release/collect_artefacts.sh OUT_DIR
set -euo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
[[ $# -eq 1 ]] || { echo "usage: $0 OUT_DIR" >&2; exit 2; }
mkdir -p "$1"
out="$(cd "$1" && pwd)"

# Fails rather than let one file replace another of the same name.
collect() {
  [[ ! -e "$out/$(basename "$1")" ]] || { echo "error: two artefacts are named $(basename "$1")" >&2; exit 1; }
  cp "$1" "$out/"
  echo "collected $(basename "$1")"
}

shopt -s nullglob
for file in "$root"/dist/release/comb-*; do collect "$file"; done

# build.sh only fills the crate's prebuilt/; packaging it is what makes a file.
if [[ -f "$root/scripts/wrappers/rust/build.sh" ]]; then
  rm -rf "$root/dist/wrappers/rust"
  (cd "$root/core_wrappers/rust" &&
    cargo package --no-verify --allow-dirty --target-dir "$root/dist/wrappers/rust/target")
  for file in "$root"/dist/wrappers/rust/target/package/*.crate; do collect "$file"; done
fi

for file in "$root"/dist/node/tarballs/*.tgz \
  "$root"/dist/wrappers/*/*.{whl,tar.gz,aar,jar,tgz,zip}; do
  collect "$file"
done
