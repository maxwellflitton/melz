#!/usr/bin/env bash
# Build libcomb (static + shared) and the header into dist/core/<target>/.
#
#   scripts/build_core.sh                 # host machine only -> dist/core/native/
#   scripts/build_core.sh desktop         # every desktop/server target
#   scripts/build_core.sh ios | android   # one mobile group
#   scripts/build_core.sh all             # everything above
#   scripts/build_core.sh x86_64-linux-gnu aarch64-macos   # named targets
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
    ios)     targets+=("${IOS_TARGETS[@]}") ;;
    android) targets+=("${ANDROID_TARGETS[@]}") ;;
    all)     targets+=("${ALL_NATIVE_TARGETS[@]}") ;;
    *)       targets+=("$arg") ;;
  esac
done

cd "$root/core"
for target in "${targets[@]}"; do
  out="$root/dist/core/$target"
  rm -rf "$out"
  args=(-Doptimize="$optimize" --prefix "$out")
  [[ "$target" != native ]] && args+=(-Dtarget="$target")
  zig build "${args[@]}"
  echo "built $out"
done
