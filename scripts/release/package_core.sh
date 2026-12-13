#!/usr/bin/env bash
# Package libcomb and comb-stdio into dist/release/, one archive per desktop
# target, with SHA256SUMS. A .tar.gz, or a .zip for Windows.
#
#   scripts/release/package_core.sh                       # every desktop target
#   scripts/release/package_core.sh aarch64-macos ...     # named targets
#
# Uses what is in dist/core/ and dist/interfaces/, building any target that is
# missing. Run scripts/build_core.sh desktop and build_interfaces.sh desktop
# first if the source has changed since. PYTHON picks the interpreter.
set -euo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
source "$root/scripts/targets.sh"

version="$(sed -n 's/^ *\.version = "\(.*\)",$/\1/p' "$root/core/build.zig.zon")"
[[ -n "$version" ]] || { echo "error: no version in core/build.zig.zon" >&2; exit 1; }

targets=("$@")
[[ $# -gt 0 ]] || targets=("${DESKTOP_TARGETS[@]}")
for target in "${targets[@]}"; do
  case " ${DESKTOP_TARGETS[*]} " in
    *" $target "*) ;;
    *) echo "error: $target is not a desktop target (see scripts/targets.sh)" >&2; exit 2 ;;
  esac
done

missing_core=()
missing_interfaces=()
for target in "${targets[@]}"; do
  [[ -d "$root/dist/core/$target" ]] || missing_core+=("$target")
  [[ -d "$root/dist/interfaces/$target" ]] || missing_interfaces+=("$target")
done
[[ ${#missing_core[@]} -eq 0 ]] || "$root/scripts/build_core.sh" "${missing_core[@]}"
[[ ${#missing_interfaces[@]} -eq 0 ]] || "$root/scripts/build_interfaces.sh" "${missing_interfaces[@]}"

# So that SHA256SUMS never lists an archive from an earlier run.
rm -rf "$root/dist/release"
"${PYTHON:-python3}" -B "$root/scripts/release/archive.py" \
  "$root/dist/release" "$root/dist" "$version" "${targets[@]}"
