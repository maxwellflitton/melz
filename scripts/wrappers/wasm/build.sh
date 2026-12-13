#!/usr/bin/env bash
# Build the npm package comb-wasm into dist/wrappers/wasm/.
#
#   scripts/wrappers/wasm/build.sh
#
#   dist/wrappers/wasm/comb-wasm/             what the package contains
#   dist/wrappers/wasm/comb-wasm-<version>.tgz  the same, as npm would publish it
#
# Needs Zig and npm. OPTIMIZE (default ReleaseSmall) picks the Zig optimise mode.
set -euo pipefail

root="$(cd "$(dirname "$0")/../../.." && pwd)"
wrapper="$root/core_wrappers/wasm"
out="$root/dist/wrappers/wasm"
package="$out/comb-wasm"

rm -rf "$out"
mkdir -p "$package"
(cd "$wrapper/module" && zig build -Doptimize="${OPTIMIZE:-ReleaseSmall}" --prefix "$package")
cp "$wrapper/index.js" "$wrapper/index.d.ts" "$wrapper/README.md" "$package/"

# The version is the core's, and is written in only here.
version="$(sed -n 's/^ *\.version = "\(.*\)",$/\1/p' "$root/core/build.zig.zon")"
node - "$wrapper/package.json" "$package/package.json" "$version" <<'JS'
const { readFileSync, writeFileSync } = require("node:fs");
const [from, to, version] = process.argv.slice(2);
const { name, ...fields } = JSON.parse(readFileSync(from, "utf8"));
writeFileSync(to, `${JSON.stringify({ name, version, ...fields }, null, 2)}\n`);
JS
(cd "$package" && npm pack --silent --pack-destination "$out" > /dev/null)

echo "built $package"
echo "comb.wasm: $(wc -c < "$package/comb.wasm" | tr -d ' ') bytes, $(gzip -9c "$package/comb.wasm" | wc -c | tr -d ' ') gzipped"
