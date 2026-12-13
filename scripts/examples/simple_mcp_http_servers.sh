#!/usr/bin/env bash
# Run every server in examples/simple_mcp_http_servers/, send each the same HTTP
# requests, and fail unless each answers as it should. The JSON must be exactly
# what comb-stdio answers. comb-http goes through the same checks first.
#
#   scripts/examples/simple_mcp_http_servers.sh
#
# Needs Zig and curl. A language whose toolchain is not installed is reported as
# SKIPPED. The web frameworks are fetched from PyPI, npm and crates.io.
set -euo pipefail

source "$(dirname "$0")/common.sh"
command -v curl > /dev/null || { echo "error: curl is not installed" >&2; exit 1; }
prepare simple_mcp_http_servers
pid=""
trap '[[ -z "$pid" ]] || kill "$pid" 2> /dev/null; rm -rf "$work"' EXIT

# One message per file. The large one is over the default limits of Express
# (100 KB) and axum (2 MB), and the huge one over the engine's (16 MiB).
mkdir "$work/messages"
cd "$work/messages"
cat > initialize <<'JSON'
{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"test","version":"1"}}}
JSON
echo '{"jsonrpc":"2.0","id":2,"method":"tools/list"}' > tools_list
echo '{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"get_note","arguments":{"path":"projects/comb"}}}' > get_note
echo '{"jsonrpc":"2.0","id":"é 漢字 🐝","method":"ping"}' > unicode
echo 'not json' > not_json
# filler <bytes>
filler() { head -c "$1" /dev/zero | tr '\0' x; }
{ printf '{"jsonrpc":"2.0","id":"'; filler 3000000; echo '","method":"ping"}'; } > large

"$root/scripts/build_interfaces.sh" native
binaries="$root/dist/interfaces/native/bin"
mkdir "$work/expected" "$work/expected.read_only"
for message in *; do
  "$binaries/comb-stdio" --vault "$vault" < "$message" > "$work/expected/$message"
  "$binaries/comb-stdio" --vault "$vault" --read-only < "$message" > "$work/expected.read_only/$message"
done
# Otherwise the comparisons below could pass without showing anything.
if ! grep -q '"isError":false' "$work/expected/get_note" ||
  ! grep -q '"write_note"' "$work/expected/tools_list" ||
  grep -q '"write_note"' "$work/expected.read_only/tools_list"; then
  echo "error: comb-stdio did not answer as expected" >&2
  exit 1
fi
echo '{"jsonrpc":"2.0","method":"notifications/initialized"}' > "$work/notification"
filler 17000000 > "$work/huge"

json=(-H "Content-Type: application/json" -H "Accept: application/json, text/event-stream")

# start <command...>: run a server, and wait until it listens on $url
start() {
  local port=$((20000 + RANDOM % 20000)) attempt
  url="http://127.0.0.1:$port"
  "$@" --port "$port" > "$work/stdout" 2> "$work/log" &
  pid=$!
  for attempt in {1..100}; do
    if ! kill -0 "$pid" 2> /dev/null; then break; fi
    if grep -q "listening on $url/mcp" "$work/log"; then return 0; fi
    sleep 0.1
  done
  echo "the server did not start:" >&2
  cat "$work/log" >&2
  return 1
}

stop() {
  kill "$pid" 2> /dev/null || true
  wait "$pid" 2> /dev/null || true
  pid=""
}

# status <wanted> <curl arguments...>: an answer with this status and no JSON
status() {
  local wanted="$1" got
  shift
  got="$(curl --silent --show-error --max-time 20 --output "$work/body" --write-out '%{http_code}' "$@")" || true
  [[ "$got" == "$wanted" ]] || { echo "status $got, not $wanted: curl $*" | cut -c1-200 >&2; return 1; }
}

# answers <directory of expected answers>
answers() {
  local message type
  for message in *; do
    type="$(curl --silent --show-error --max-time 20 "${json[@]}" --data-binary "@$message" \
      --output "$work/body" --write-out '%{http_code} %{content_type}' "$url/mcp")" || return 1
    [[ "$type" == "200 application/json"* ]] || { echo "$message: $type" >&2; return 1; }
    echo >> "$work/body" # comb-stdio ends its answers with a newline
    cmp "$1/$message" "$work/body" >&2 || return 1
  done
}

# Many at once, which share the one store.
at_once() {
  local i jobs=()
  for i in {1..20}; do
    curl --silent --max-time 20 "${json[@]}" --data-binary @get_note --output "$work/body.$i" "$url/mcp" &
    jobs+=($!)
  done
  wait "${jobs[@]}" || return 1
  for i in {1..20}; do
    echo >> "$work/body.$i"
    cmp "$1/get_note" "$work/body.$i" >&2 || return 1
  done
}

http_rules() {
  status 202 "${json[@]}" --data-binary "@$work/notification" "$url/mcp" &&
    { [[ ! -s "$work/body" ]] || { echo "a 202 with a body" >&2; return 1; }; } &&
    status 200 -H "Content-Type: application/json; charset=utf-8" --data-binary @get_note "$url/mcp" &&
    status 200 "${json[@]}" --request POST --data-binary "" "$url/mcp" &&
    status 403 "${json[@]}" -H "Origin: https://evil.example" --data-binary @get_note "$url/mcp" &&
    status 415 -H "Content-Type: text/plain" --data-binary @get_note "$url/mcp" &&
    status 405 "$url/mcp" &&
    status 405 --request DELETE "$url/mcp" &&
    status 404 "${json[@]}" --data-binary @get_note "$url/elsewhere" &&
    status 413 "${json[@]}" --data-binary "@$work/huge" "$url/mcp"
}

# serves <name> <command...>
serves() {
  local name="$1" writable="$work/expected" result=0
  shift
  # The WASM server is read-only whatever it is told.
  [[ "$name" != wasm ]] || writable="$work/expected.read_only"

  { start "$@" --vault "$vault" && answers "$writable" && at_once "$writable" && http_rules; } || result=1
  stop
  [[ "$result" == 0 ]] || { cat "$work/log" >&2; return 1; }
  { start "$@" --vault "$vault" --read-only && answers "$work/expected.read_only"; } || result=1
  stop
  [[ "$result" == 0 ]] || return 1

  # Refused, and not left running with the notes writable.
  "$@" --vault "$vault" --readonly > /dev/null 2>&1 &
  pid=$!
  for _ in {1..50}; do
    if ! kill -0 "$pid" 2> /dev/null; then break; fi
    sleep 0.1
  done
  if kill -0 "$pid" 2> /dev/null; then
    stop
    echo "a misspelt --read-only was accepted" >&2
    return 1
  fi
  pid=""
}

check() { if serves "$@"; then pass "$1"; else fail "$1"; fi; }

echo "== comb-http"
serves comb-http "$binaries/comb-http" || { echo "error: comb-http failed the checks" >&2; exit 1; }

if have python python3; then build_python "flask>=3.1,<4" "waitress>=3.0.1,<4"; check python "${server[@]}"; fi
if have node node npm; then build_node; check node "${server[@]}"; fi
if have rust cargo; then build_rust; check rust "${server[@]}"; fi
if have golang go && have_cgo; then build_golang; check golang "${server[@]}"; fi
if have wasm node npm; then build_wasm; check wasm "${server[@]}"; fi
report simple_mcp_http_servers
