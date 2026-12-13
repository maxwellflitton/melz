#!/usr/bin/env bash
# Build the npm packages, install the tarballs into a temporary directory, and
# run the tests there under Node, then under Bun and Deno if they are installed.
# Nothing is fetched: npm runs offline.
set -euo pipefail

root="$(cd "$(dirname "$0")/../../.." && pwd)"
wrapper="$root/core_wrappers/node"
"$root/scripts/wrappers/node/build.sh"
"$root/scripts/build_core.sh" native

work="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "$work"' EXIT
tarballs="$root/dist/node/tarballs"
main="$(node -p "require('$wrapper/package.json').name")"
export COMB_TEST_PACKAGE="$main"
export COMB_TEST_VERSION="$(sed -n 's/^ *\.version = "\(.*\)",$/\1/p' "$root/core/build.zig.zon")"
export COMB_TEST_CASES="$root/core/tests/conformance/cases"
export COMB_TEST_LIBRARY_DIRECTORY="$root/dist/core/native/lib"
export COMB_TEST_BARE="$work/bare"
unset COMB_LIBRARY_PATH COMB_ADDON_PATH

# Every platform package is offered, so this also tests that npm picks by `os`,
# `cpu` and `libc`.
install() { # directory, npm arguments...
  local directory="$1"
  shift
  (cd "$directory" && npm install --offline --no-audit --no-fund --loglevel=error "$@")
}
mkdir "$work/project" "$work/bare"
node - "$tarballs" "$main" "$COMB_TEST_VERSION" "$work" <<'JS'
const { readdirSync, writeFileSync } = require("node:fs");
const [tarballs, main, version, work] = process.argv.slice(2);
const file = (name) => `file:${tarballs}/${name.replace("@", "").replace("/", "-")}-${version}.tgz`;
const { optionalDependencies } = require(`${tarballs}/../packages/${main}/package.json`);
const names = Object.keys(optionalDependencies);
if (readdirSync(tarballs).length !== names.length + 1) throw new Error("a tarball is missing");
const write = (directory, fields) =>
  writeFileSync(`${work}/${directory}/package.json`, JSON.stringify({ private: true, type: "module", ...fields }));
write("bare", { dependencies: { [main]: file(main) } });
write("project", {
  dependencies: { [main]: file(main) },
  optionalDependencies: Object.fromEntries(names.map((name) => [name, file(name)])),
});
JS
install "$work/project"
install "$work/bare" --omit=optional

cp "$wrapper"/test/*.{js,cjs} "$work/project/"
sed "s|PACKAGE|$main|" "$wrapper/test/types.ts" > "$work/project/types.ts"

# A library with an ABI version that no wrapper knows.
echo 'export fn comb_abi_version() callconv(.c) u32 { return 999; }' > "$work/other_abi.zig"
export COMB_TEST_OTHER_ABI="$work/other_abi.library"
(cd "$work" && zig build-lib -dynamic other_abi.zig -femit-bin="$COMB_TEST_OTHER_ABI")

cd "$work/project"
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
  deno test --allow-all --no-check
  deno check types.ts
else
  echo "== deno is not installed: NOT TESTED"
fi
