#!/usr/bin/env bash
# Run every Zig test in the repo: the core, then each interface.
# Wrapper tickets add their own scripts/wrappers/<lang>/test.sh.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"

for pkg in core interfaces/*/; do
  pkg="${pkg%/}"
  [[ -f "$root/$pkg/build.zig" ]] || continue
  echo "== zig build test: $pkg"
  (cd "$root/$pkg" && zig build test --summary all)
done
