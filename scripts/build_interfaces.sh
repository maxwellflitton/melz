#!/usr/bin/env bash
# Build every interface executable into dist/interfaces/<target>/bin/.
#
#   scripts/build_interfaces.sh            # host machine only -> dist/interfaces/native/
#   scripts/build_interfaces.sh desktop    # every desktop/server target
#   scripts/build_interfaces.sh x86_64-linux-gnu aarch64-macos   # named targets
#
# OPTIMIZE (default ReleaseSafe) picks the Zig optimise mode.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
source "$root/scripts/targets.sh"
optimize="${OPTIMIZE:-ReleaseSafe}"

targets=()
for arg in "${@:-native}"; do
  case "$arg" in
    native)  targets+=(native) ;;
    desktop) targets+=("${DESKTOP_TARGETS[@]}") ;;
    *)       targets+=("$arg") ;;
  esac
done

for target in "${targets[@]}"; do
  out="$root/dist/interfaces/$target"
  rm -rf "$out"
  args=(-Doptimize="$optimize" --prefix "$out")
  [[ "$target" != native ]] && args+=(-Dtarget="$target")
  for pkg in "$root"/interfaces/*/; do
    [[ -f "$pkg/build.zig" ]] || continue
    (cd "$pkg" && zig build "${args[@]}")
  done
  echo "built $out"
done
