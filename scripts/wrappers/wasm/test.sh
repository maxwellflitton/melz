#!/usr/bin/env bash
# Build the npm package, install the tarball into a temporary directory, and run
# the tests there under Node, then under Bun and Deno if they are installed.
# Nothing is fetched: npm runs offline.
set -euo pipefail

root="$(cd "$(dirname "$0")/../../.." && pwd)"
wrapper="$root/core_wrappers/wasm"
"$root/scripts/wrappers/wasm/build.sh"

work="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "$work"' EXIT
export COMB_TEST_VERSION="$(sed -n 's/^ *\.version = "\(.*\)",$/\1/p' "$root/core/build.zig.zon")"
export COMB_TEST_CASES="$root/core/tests/conformance/cases"

echo '{"private":true,"type":"module"}' > "$work/package.json"
cp "$wrapper"/test/* "$work/"
# A module with an ABI version that no wrapper knows.
echo 'export fn comb_abi_version() u32 { return 999; }' > "$work/other_abi.zig"
cd "$work"
zig build-exe other_abi.zig -target wasm32-freestanding -fno-entry -rdynamic -O ReleaseSmall \
  -femit-bin=other_abi.wasm
npm install --offline --no-audit --no-fund --loglevel=error \
  "$root/dist/wrappers/wasm/comb-wasm-$COMB_TEST_VERSION.tgz"

echo "== node $(node --version)"
node --test
if command -v bun >/dev/null; then
  echo "== bun $(bun --version)"
  bun test
else
  echo "== bun is not installed: NOT TESTED"
fi
if command -v deno >/dev/null; then
  echo "== $(deno --version | head -1)"
  deno test --no-check --allow-read --allow-env
  deno check types.ts
else
  echo "== deno is not installed: NOT TESTED"
fi
