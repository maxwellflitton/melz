#!/usr/bin/env bash
# Fill core_wrappers/rust/prebuilt/ with static libraries from dist/core/.
# Run scripts/build_core.sh first.
#
#   scripts/wrappers/rust/build.sh            # every desktop/server target
#   scripts/wrappers/rust/build.sh ios | android | all
#   scripts/wrappers/rust/build.sh aarch64-macos x86_64-linux-gnu
set -euo pipefail

root="$(cd "$(dirname "$0")/../../.." && pwd)"
source "$root/scripts/targets.sh"
crate="$root/core_wrappers/rust"

# A wrapper's version equals the core's.
core_version="$(sed -n 's/^ *\.version = "\(.*\)",$/\1/p' "$root/core/build.zig.zon")"
crate_version="$(sed -n 's/^version = "\(.*\)"$/\1/p' "$crate/Cargo.toml")"
if [[ -z "$core_version" || "$core_version" != "$crate_version" ]]; then
  echo "error: Cargo.toml has version '$crate_version', core/build.zig.zon has '$core_version'" >&2
  exit 1
fi

targets=()
for arg in "${@:-desktop}"; do
  case "$arg" in
    desktop) targets+=("${DESKTOP_TARGETS[@]}") ;;
    ios)     targets+=("${IOS_TARGETS[@]}") ;;
    android) targets+=("${ANDROID_TARGETS[@]}") ;;
    all)     targets+=("${ALL_NATIVE_TARGETS[@]}") ;;
    *)       targets+=("$arg") ;;
  esac
done

for target in "${targets[@]}"; do
  name=libcomb.a
  [[ "$target" == *-windows-* ]] && name=comb_static.lib
  library="$root/dist/core/$target/lib/$name"
  if [[ ! -f "$library" ]]; then
    echo "error: $library is missing; run scripts/build_core.sh $target" >&2
    exit 1
  fi
  rm -rf "$crate/prebuilt/$target"
  mkdir -p "$crate/prebuilt/$target"
  cp "$library" "$crate/prebuilt/$target/$name"
  echo "filled prebuilt/$target"
done
