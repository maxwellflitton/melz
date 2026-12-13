#!/usr/bin/env bash
# Fill core_wrappers/golang/lib/ with the static libraries the default link
# mode uses, then build the module.
#
# Builds libcomb for this machine first. Other platforms are copied if they are
# already in dist/core/, however old, so for all of them run `scripts/build_core.sh desktop` first.
set -euo pipefail

root="$(cd "$(dirname "$0")/../../.." && pwd)"
module="$root/core_wrappers/golang"

# The host is built by its target name, not as "native": a bundled library must
# not depend on this machine's CPU or OS version.
case "$(cd "$module" && go env GOHOSTOS)_$(cd "$module" && go env GOHOSTARCH)" in
  linux_amd64)   host=x86_64-linux-gnu ;;
  linux_arm64)   host=aarch64-linux-gnu ;;
  darwin_amd64)  host=x86_64-macos ;;
  darwin_arm64)  host=aarch64-macos ;;
  windows_amd64) host=x86_64-windows-gnu ;;
  windows_arm64) host=aarch64-windows-gnu ;;
  *) echo "no bundled library for this platform" >&2; exit 1 ;;
esac
# "native" as well, for the comb_system tests.
"$root/scripts/build_core.sh" native "$host"

# The module carries its own copy of the header, which is committed.
cp "${root:?}/core/include/comb.h" "${module:?}/comb.h"

# Drop libraries left by an earlier run.
rm -f "${module:?}"/lib/*/libcomb.a

# copy <dist/core directory> <goos_goarch>
copy() {
  local from="$root/dist/core/$1/lib" name=libcomb.a
  # On Windows the static library has another name; libcomb.a is not built.
  [[ "$2" == windows_* ]] && name=comb_static.lib
  [[ -f "$from/$name" ]] || return 0
  mkdir -p "$module/lib/$2"
  cp "$from/$name" "$module/lib/$2/libcomb.a"
  echo "lib/$2/libcomb.a from dist/core/$1"
}

# The Linux libraries need no particular libc, so the gnu build serves musl too.
copy x86_64-linux-gnu linux_amd64
copy aarch64-linux-gnu linux_arm64
copy x86_64-macos darwin_amd64
copy aarch64-macos darwin_arm64
copy x86_64-windows-gnu windows_amd64
copy aarch64-windows-gnu windows_arm64

cd "$module"
go build ./...
