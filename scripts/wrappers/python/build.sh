#!/usr/bin/env bash
# Build the Python sdist and every wheel into dist/wrappers/python/: one wheel
# per desktop target with the shared library in it, and one without.
#
#   scripts/wrappers/python/build.sh
#
# Uses the libraries in dist/core/, building any target that is missing. Run
# scripts/build_core.sh desktop first if the core has changed since.
set -euo pipefail

root="$(cd "$(dirname "$0")/../../.." && pwd)"
source "$root/scripts/targets.sh"
python="${PYTHON:-python3}"

missing=()
for target in "${DESKTOP_TARGETS[@]}"; do
  [[ -d "$root/dist/core/$target" ]] || missing+=("$target")
done
[[ ${#missing[@]} -eq 0 ]] || "$root/scripts/build_core.sh" "${missing[@]}"

out="$root/dist/wrappers/python"
rm -rf "$out"
"$python" -B "$root/core_wrappers/python/build_backend.py" \
  "$out" "$root/dist/core" "${DESKTOP_TARGETS[@]}"
