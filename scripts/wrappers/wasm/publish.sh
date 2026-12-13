#!/usr/bin/env bash
# Build the npm package and publish it. A dry run unless told otherwise.
#
#   scripts/wrappers/wasm/publish.sh             # show what would be published
#   scripts/wrappers/wasm/publish.sh --publish   # publish; needs `npm login`
set -euo pipefail

root="$(cd "$(dirname "$0")/../../.." && pwd)"
arguments=(--dry-run)
case "${1:-}" in
  "") ;;
  --publish) arguments=() ;;
  *) echo "usage: $0 [--publish]" >&2; exit 2 ;;
esac

"$root/scripts/wrappers/wasm/build.sh"
# The odd expansion is for bash 3.2, where an empty array counts as unset.
npm publish ${arguments[@]+"${arguments[@]}"} --access public "$root"/dist/wrappers/wasm/comb-wasm-*.tgz
[[ ${#arguments[@]} -eq 0 ]] || echo "Dry run: nothing was published."
