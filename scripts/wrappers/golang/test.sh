#!/usr/bin/env bash
# Test the Go wrapper on this machine, in both link modes.
set -euo pipefail

root="$(cd "$(dirname "$0")/../../.." && pwd)"
module="$root/core_wrappers/golang"

# Checked before build.sh refreshes the copy, so that drift fails.
if ! cmp -s "$root/core/include/comb.h" "$module/comb.h"; then
  echo "core_wrappers/golang/comb.h differs from core/include/comb.h: run build.sh and commit it" >&2
  exit 1
fi

"$root/scripts/wrappers/golang/build.sh"
cd "$module"

unformatted="$(gofmt -l .)"
if [[ -n "$unformatted" ]]; then
  echo "gofmt needed: $unformatted" >&2
  exit 1
fi
if grep -q '^require' go.mod; then
  echo "go.mod must have no requirements" >&2
  exit 1
fi

# -count=1 because Go does not notice that a C library has changed.
echo "== bundled static library"
go vet ./...
go test -count=1 -race ./...

echo "== -tags comb_system, dist/core/native/lib"
lib="$root/dist/core/native/lib"
# The rpath finds the shared library on macOS and Linux, and PATH does the DLL
# on Windows.
export CGO_LDFLAGS="-L$lib -Wl,-rpath,$lib"
export PATH="$root/dist/core/native/bin:$PATH"
go vet -tags comb_system ./...
go test -count=1 -race -tags comb_system ./...
