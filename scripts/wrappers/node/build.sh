#!/usr/bin/env bash
# Build the npm packages into dist/node/: the main package, and one package per
# desktop target with the Node addon and the shared libcomb.
#
#   scripts/wrappers/node/build.sh
#
#   dist/node/packages/<name>/   what each package contains
#   dist/node/tarballs/*.tgz     the same, as npm would publish it
#
# Needs Zig and npm. OPTIMIZE (default ReleaseSafe) picks the Zig optimise mode.
set -euo pipefail

root="$(cd "$(dirname "$0")/../../.." && pwd)"
source "$root/scripts/targets.sh"
export OPTIMIZE="${OPTIMIZE:-ReleaseSafe}"

"$root/scripts/build_core.sh" "${DESKTOP_TARGETS[@]}"

out="$root/dist/node"
rm -rf "$out"
for target in "${DESKTOP_TARGETS[@]}"; do
  (cd "$root/core_wrappers/node/addon" &&
    zig build -Dtarget="$target" -Doptimize="$OPTIMIZE" --prefix "$out/addon/$target")
  echo "built $out/addon/$target"
done

node "$root/scripts/wrappers/node/package.mjs" "${DESKTOP_TARGETS[@]}"
