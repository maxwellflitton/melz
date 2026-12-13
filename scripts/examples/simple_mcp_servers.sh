#!/usr/bin/env bash
# Run every server in examples/simple_mcp_servers/ against the same messages and
# fail unless each answers exactly as comb-stdio does.
#
#   scripts/examples/simple_mcp_servers.sh
#
# Needs Zig. A language whose toolchain is not installed is reported as SKIPPED.
# Nothing is fetched: every package comes from this checkout.
set -euo pipefail

offline=true
source "$(dirname "$0")/common.sh"
prepare simple_mcp_servers

# The notification must get no answer. The ping has a raw U+2028 in its id, which
# some line readers split at, and no newline at its end.
{
  cat <<'JSON'
{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"test","version":"1"}}}
{"jsonrpc":"2.0","method":"notifications/initialized"}
{"jsonrpc":"2.0","id":2,"method":"tools/list"}
{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"get_note","arguments":{"path":"projects/comb"}}}
JSON
  printf '{"jsonrpc":"2.0","id":"\xe2\x80\xa8","method":"ping"}'
} > "$work/requests"

"$root/scripts/build_interfaces.sh" native
stdio="$root/dist/interfaces/native/bin/comb-stdio"
"$stdio" --vault "$vault" < "$work/requests" > "$work/expected"
"$stdio" --vault "$vault" --read-only < "$work/requests" > "$work/expected.read_only"

# Four answers, the third a note, and write tools only when writable. Otherwise
# the comparisons below could pass without showing anything.
for expected in "$work/expected" "$work/expected.read_only"; do
  if [[ "$(wc -l < "$expected")" -ne 4 ]] || ! sed -n 3p "$expected" | grep -q '"isError":false'; then
    echo "error: comb-stdio did not answer as expected:" >&2
    cat "$expected" >&2
    exit 1
  fi
done
if ! grep -q '"write_note"' "$work/expected" || grep -q '"write_note"' "$work/expected.read_only"; then
  echo "error: comb-stdio lists the wrong tools" >&2
  exit 1
fi

# compare <language> <expected file> <command...>
compare() {
  local language="$1" expected="$2"
  shift 2
  "$@" < "$work/requests" > "$work/actual" 2> "$work/log" || { cat "$work/log" >&2; return 1; }
  diff "$expected" "$work/actual" >&2 || return 1
  # Logging belongs on stderr; that it is not on stdout was just checked.
  grep -q serving "$work/log" || { echo "$language did not log to stderr" >&2; return 1; }
}

# check <language> <command...>: without and with --read-only, and a misspelling.
check() {
  local language="$1" writable="$work/expected"
  shift
  # The WASM server is read-only whatever it is told.
  [[ "$language" != wasm ]] || writable="$work/expected.read_only"
  if compare "$language" "$writable" "$@" --vault "$vault" &&
    compare "$language" "$work/expected.read_only" "$@" --vault "$vault" --read-only &&
    ! "$@" --vault "$vault" --readonly < /dev/null > /dev/null 2>&1; then
    pass "$language"
  else
    fail "$language"
  fi
}

if have python python3; then build_python; check python "${server[@]}"; fi
if have node node npm; then build_node; check node "${server[@]}"; fi
if have rust cargo; then build_rust; check rust "${server[@]}"; fi
if have golang go && have_cgo; then build_golang; check golang "${server[@]}"; fi
if have wasm node npm; then build_wasm; check wasm "${server[@]}"; fi
report simple_mcp_servers
