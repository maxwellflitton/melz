#!/usr/bin/env bash
# Run every server in examples/oauth_mcp_servers/ against the test issuer, and fail
# unless each lets in exactly the tokens that it should.
#
#   scripts/examples/oauth_mcp_servers.sh
#
# Needs Zig, curl, and Node for the test issuer. A language whose toolchain is not
# installed is reported as SKIPPED. What Python and Rust need to check signatures is
# fetched from PyPI and crates.io. Takes a while, as it waits for keys to be replaced.
set -euo pipefail

source "$(dirname "$0")/common.sh"
for program in curl node; do
  command -v "$program" > /dev/null || { echo "error: $program is not installed" >&2; exit 1; }
done
prepare oauth_mcp_servers
pid="" issuer_pid=""
trap '{ kill $pid $issuer_pid; wait; } 2> /dev/null || true; rm -rf "$work"' EXIT

mkdir "$work/messages"
cd "$work/messages"
echo '{"jsonrpc":"2.0","id":1,"method":"tools/list"}' > tools_list
echo '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"get_note","arguments":{"path":"projects/comb"}}}' > get_note
echo '{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"write_note","arguments":{"path":"written.md","content":"by a test\n"}}}' > write_note
echo '{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"delete_note","arguments":{"path":"projects/comb.md"}}}' > delete_note
echo '{"jsonrpc":"2.0","method":"notifications/initialized"}' > notification
head -c 17000000 /dev/zero | tr '\0' x > huge

"$root/scripts/build_interfaces.sh" native
stdio="$root/dist/interfaces/native/bin/comb-stdio"
for message in tools_list get_note; do
  "$stdio" --vault "$vault" < "$message" > "$message.writer"
  "$stdio" --vault "$vault" --read-only < "$message" > "$message.reader"
done
# Otherwise the comparisons below could pass without showing anything.
if ! grep -q '"isError":false' get_note.reader || ! grep -q '"write_note"' tools_list.writer ||
  grep -qE '"(write|delete)_note"' tools_list.reader; then
  echo "error: comb-stdio did not answer as expected" >&2
  exit 1
fi

# wait_for <pid> <log> <text>
wait_for() {
  local attempt
  for attempt in {1..100}; do
    if ! kill -0 "$1" 2> /dev/null; then break; fi
    if grep -q "$3" "$2"; then return 0; fi
    sleep 0.1
  done
  echo "did not start:" >&2
  cat "$2" >&2
  return 1
}

free_port() { node -e 'const s = require("net").createServer().listen(0, "127.0.0.1", () => { console.log(s.address().port); s.close(); })'; }

port="$(free_port)"
issuer="http://127.0.0.1:$port"
"$(real_node)" "$root/examples/oauth_mcp_servers/test_idp/idp.js" --port "$port" 2> "$work/issuer.log" &
issuer_pid=$!
wait_for "$issuer_pid" "$work/issuer.log" "issuing test tokens"

# The URL that clients would use, through a proxy. Not where the server listens.
audience="https://notes.example/mcp"
metadata="https://notes.example/.well-known/oauth-protected-resource/mcp"

# token <claims> [forge]: the claims are added to valid ones
token() {
  curl --silent --show-error --fail "$issuer/token?forge=${2:-}" \
    --data "{\"aud\":\"$audience\",${1#\{}"
}
now="$(date +%s)"

# start <read only> <command...>: run a server on a copy of the notes
start() {
  local read_only="$1" port
  shift
  port="$(free_port)"
  url="http://127.0.0.1:$port"
  rm -rf "$work/notes"
  cp -R "$vault" "$work/notes"
  find "$work/notes" -name '*.md' -exec touch -r "$vault/projects/comb.md" {} +
  VAULT_PATH="$work/notes" READ_ONLY="$read_only" PORT="$port" OAUTH_ISSUER="$issuer" \
    OAUTH_JWKS_URL="$issuer/jwks.json" OAUTH_AUDIENCE="$audience" \
    "$@" > "$work/stdout" 2> "$work/log" &
  pid=$!
  wait_for "$pid" "$work/log" "listening on $url/mcp"
}

stop() {
  kill "$pid" 2> /dev/null || true
  wait "$pid" 2> /dev/null || true
  pid=""
}

complain() { echo "$*" >&2; return 1; }

# request <wanted status> <curl arguments...>: the answer is in $work/body
request() {
  local wanted="$1" got
  shift
  got="$(curl --silent --show-error --max-time 20 --dump-header "$work/headers" \
    --output "$work/body" --write-out '%{http_code}' "$@")" || true
  [[ "$got" == "$wanted" ]] || complain "status $got, not $wanted: curl $(echo "$*" | cut -c1-200)"
}

# post <wanted status> <token> <message> [curl arguments...]
post() {
  local wanted="$1" token="$2" message="$3"
  shift 3
  request "$wanted" -H "Authorization: Bearer $token" -H "Content-Type: application/json" \
    -H "Accept: application/json, text/event-stream" --data-binary "@$message" "$@" "$url/mcp"
}

# challenged <error, or nothing>: the last answer said how to get a token
challenged() {
  local got wanted="Bearer ${1:+error=\"$1\", }resource_metadata=\"$metadata\", scope=\"$offered\""
  got="$(tr -d '\r' < "$work/headers" | sed -n 's/^[Ww][Ww][Ww]-[Aa]uthenticate: //p')"
  [[ "$got" == "$wanted" ]] || complain "WWW-Authenticate: $got, not: $wanted" || return 1
  [[ ! -s "$work/body" ]] || complain "a refusal with a body"
}

# refused <what> <claims> [forge]
refused() {
  local what="$1" bad
  shift
  bad="$(token "$@")" && post 401 "$bad" get_note && challenged invalid_token ||
    complain "wrongly treated: $what"
}

no_token() {
  local headers=(-H "Content-Type: application/json" --data-binary @get_note "$url/mcp")
  request 401 "${headers[@]}" && challenged "" &&
    request 401 -H "Authorization: Basic dTpw" "${headers[@]}" && challenged "" &&
    # Where tokens must not be, because URLs end up in logs.
    request 401 -H "Content-Type: application/json" --data-binary @get_note "$url/mcp?access_token=$reads" &&
    challenged ""
}

bad_tokens() {
  refused "another audience" '{"aud":"https://other.example/mcp"}' &&
    refused "a longer audience" "{\"aud\":\"$audience/more\"}" &&
    refused "a list of other audiences" '{"aud":["https://other.example/mcp"]}' &&
    refused "no audience" '{"aud":null}' &&
    refused "another issuer" '{"iss":"https://evil.example"}' &&
    refused "an issuer with a slash" "{\"iss\":\"$issuer/\"}" &&
    refused "no issuer" '{"iss":null}' &&
    refused "expired" "{\"exp\":$((now - 60))}" &&
    refused "no expiry" '{"exp":null}' &&
    refused "not valid yet" "{\"nbf\":$((now + 3600))}" &&
    refused "a key that is not published" '{"scope":"notes:read"}' stranger &&
    refused "a key for another use" '{"scope":"notes:read"}' encryption &&
    refused "changed claims" '{"scope":"notes:read"}' tampered &&
    refused "no signature" '{"scope":"notes:read"}' none &&
    refused "the public key as a secret" '{"scope":"notes:read"}' hs256 &&
    refused "an unknown extension" '{"scope":"notes:read"}' crit &&
    post 401 "not-a-token" get_note && challenged invalid_token &&
    post 401 "a.b.c" get_note && challenged invalid_token &&
    post 401 "$reads.more" get_note && challenged invalid_token
}

# answers <token> <reader or writer>: as comb-stdio does
answers() {
  local message
  for message in tools_list get_note; do
    post 200 "$1" "$message" || return 1
    grep -qi '^content-type: application/json' "$work/headers" || complain "not JSON" || return 1
    { cat "$work/body"; echo; } | cmp "$message.$2" - >&2 || return 1
  done
}

# cannot_write <token>: nor delete, and the notes are as they were
cannot_write() {
  local message
  for message in write_note delete_note; do
    post 200 "$1" "$message" || return 1
    grep -q "Unknown tool: $message" "$work/body" || complain "$message: $(cat "$work/body")" || return 1
  done
  diff -r "$vault" "$work/notes" >&2
}

can_write() {
  post 200 "$1" write_note && grep -q '"isError":false' "$work/body" &&
    [[ "$(cat "$work/notes/written.md")" == "by a test" ]] || complain "could not write" || return 1
  # At once, through the other store.
  post 200 "$reads" get_note && sed 's/projects\/comb/written/' get_note > get_written &&
    post 200 "$reads" get_written && grep -q 'by a test' "$work/body" || complain "could not read it back" || return 1
  post 200 "$1" delete_note && [[ ! -e "$work/notes/projects/comb.md" ]] || complain "could not delete"
}

metadata_is_right() {
  request 200 "$url/.well-known/oauth-protected-resource/mcp" &&
    grep -qi '^content-type: application/json' "$work/headers" &&
    node -e '
      const { deepStrictEqual } = require("assert");
      const [file, resource, issuer, scopes] = process.argv.slice(1);
      deepStrictEqual(JSON.parse(require("fs").readFileSync(file)), {
        resource, authorization_servers: [issuer], scopes_supported: scopes.split(" "),
        bearer_methods_supported: ["header"],
      });' "$work/body" "$audience" "$issuer" "$offered"
}

http_rules() {
  post 202 "$reads" notification && { [[ ! -s "$work/body" ]] || complain "a 202 with a body"; } &&
    post 403 "$reads" get_note -H "Origin: https://evil.example" &&
    request 415 -H "Authorization: Bearer $reads" -H "Content-Type: text/plain" --data-binary @get_note "$url/mcp" &&
    request 200 -H "authorization: bearer $reads" -H "Content-Type: application/json; charset=utf-8" \
      --data-binary @get_note "$url/mcp" &&
    request 405 "$url/mcp" && request 405 --request DELETE "$url/mcp" &&
    request 404 --data-binary @get_note "$url/elsewhere" && request 404 "$url/elsewhere" &&
    post 413 "$reads" huge && post 401 "not-a-token" huge
}

# Many at once, the first of which has to get the keys.
at_once() {
  local i jobs=()
  for i in {1..20}; do
    curl --silent --max-time 20 -H "Authorization: Bearer $reads" -H "Content-Type: application/json" \
      --data-binary @get_note --output "$work/body.$i" "$url/mcp" &
    jobs+=($!)
  done
  wait "${jobs[@]}" || return 1
  for i in {1..20}; do
    { cat "$work/body.$i"; echo; } | cmp get_note.reader - >&2 || return 1
  done
}

fetches() { grep -c "GET /jwks.json" "$work/issuer.log"; }

# The issuer replaces its key. Tokens signed with the new one are accepted within the
# ten seconds that the server may wait, and those signed with the old one are not.
new_key() {
  local before new attempt
  before="$(fetches)"
  curl --silent --show-error --fail --request POST "$issuer/rotate" || return 1
  new="$(token '{"scope":"notes:read"}')" || return 1
  for attempt in {1..30}; do
    if post 200 "$new" get_note 2> /dev/null; then break; fi
    sleep 0.5
  done
  post 200 "$new" get_note && post 401 "$reads" get_note && challenged invalid_token || return 1
  # Nobody can make the server ask for the keys over and over.
  for attempt in {1..20}; do post 401 "$reads" get_note || return 1; done
  [[ $(($(fetches) - before)) -le 3 ]] || complain "asked for the keys $(($(fetches) - before)) times"
}

# misconfigured <command...>: stops at once, rather than serve with a setting missing
misconfigured() {
  local missing
  local settings=(VAULT_PATH="$work/notes" OAUTH_ISSUER="$issuer" OAUTH_JWKS_URL="$issuer/jwks.json"
    OAUTH_AUDIENCE="$audience")
  for missing in OAUTH_ISSUER= OAUTH_JWKS_URL= OAUTH_AUDIENCE= VAULT_PATH= READ_ONLY=yes; do
    env "${settings[@]}" "PORT=$(free_port)" "$missing" "$@" > /dev/null 2>&1 &
    pid=$!
    for _ in {1..50}; do
      if ! kill -0 "$pid" 2> /dev/null; then break; fi
      sleep 0.1
    done
    if kill -0 "$pid" 2> /dev/null; then
      stop
      complain "ran with $missing"
      return 1
    fi
    pid=""
  done
}

# scopes <name>
scopes() {
  local none both list
  none="$(token '{"scope":"profile notes:reader"}')" && post 403 "$none" get_note && challenged insufficient_scope || return 1
  none="$(token '{"scope":null}')" && post 403 "$none" get_note && challenged insufficient_scope || return 1
  list="$(token "{\"aud\":[\"https://other.example\",\"$audience\"]}")" && post 200 "$list" get_note || return 1
  both="$(token '{"scope":"openid notes:read notes:write"}')" || return 1
  answers "$reads" reader && cannot_write "$reads" || return 1
  if [[ "$1" == wasm ]]; then
    answers "$writes" reader && answers "$both" reader && cannot_write "$both"
  else
    answers "$writes" writer && answers "$both" writer && can_write "$both"
  fi
}

# protects <name> <command...>
protects() {
  local name="$1" result=0 offered="notes:read notes:write" reads writes
  shift
  # The WASM server is read-only whatever it is told.
  [[ "$name" != wasm ]] || offered="notes:read"
  reads="$(token '{"scope":"notes:read"}')" && writes="$(token '{"scope":"notes:write"}')" || return 1

  { start false "$@" && at_once && metadata_is_right && no_token && bad_tokens && http_rules &&
    scopes "$name" && new_key; } || result=1
  stop
  [[ "$result" == 0 ]] || { tail -20 "$work/log" >&2; return 1; }
  # A token is a secret, and logs are not.
  if grep -q 'eyJ' "$work/log" "$work/stdout"; then complain "a token is in the log" || return 1; fi

  offered="notes:read"
  writes="$(token '{"scope":"notes:write"}')" || return 1
  { start true "$@" && metadata_is_right && no_token && answers "$writes" reader && cannot_write "$writes"; } || result=1
  stop
  [[ "$result" == 0 ]] || { tail -20 "$work/log" >&2; return 1; }
  misconfigured "$@"
}

check() { if protects "$@"; then pass "$1"; else fail "$1"; fi; }

if have python python3; then build_python "pyjwt[crypto]>=2.15,<3"; check python "${server[@]}"; fi
if have node npm; then build_node; check node "${server[@]}"; fi
if have rust cargo; then build_rust; check rust "${server[@]}"; fi
if have golang go && have_cgo; then build_golang; check golang "${server[@]}"; fi
if have wasm npm; then build_wasm; check wasm "${server[@]}"; fi
report oauth_mcp_servers
