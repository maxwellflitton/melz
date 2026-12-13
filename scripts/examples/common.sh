# What the scripts in this directory share. Source it; do not run it.
#
#   prepare <group>              copy examples/<group>/ to a temporary directory
#   have <language> <program...> whether the programs are installed, else skip
#   have_cgo                     the same for what Go needs to call C
#   build_<language>             build the wrapper and the example; the command
#                                that runs the example is then in `server`
#   pass, fail, skip <language>  record a result
#   report <group>               print the results; fails unless all is well
#
# Set offline=true first to make sure that the builds fetch nothing.

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
vault="$root/core/tests/fixtures/vaults/basic"
offline="${offline:-false}"
unset COMB_LIBRARY_PATH COMB_ADDON_PATH COMB_LIB_DIR COMB_LINK
passed=() failed=() skipped=() server=()

# Builds in a copy, so that nothing is left in the checkout. The links beside it
# keep the examples' relative paths to the wrappers working.
prepare() {
  local group="$1" language
  work="$(cd "$(mktemp -d)" && pwd -P)"
  trap 'rm -rf "$work"' EXIT
  examples="$work/examples/$group"
  mkdir -p "$examples"
  ln -s "$root/core_wrappers" "$root/dist" "$work/"
  for language in python node rust golang wasm; do
    mkdir "$examples/$language"
    # Not what an earlier run by hand may have installed or built.
    (cd "$root/examples/$group/$language" &&
      tar -cf - --exclude .venv --exclude node_modules --exclude target .) |
      tar -xf - -C "$examples/$language"
  done
  # Up to date, because the wrapper scripts may take libraries from here as they
  # find them.
  "$root/scripts/build_core.sh" desktop
}

have() {
  local language="$1" program
  shift
  for program in "$@"; do
    if ! command -v "$program" > /dev/null; then
      skip "$language" "$program is not installed"
      return 1
    fi
  done
}

have_cgo() {
  # Go turns it off when there is no compiler.
  [[ "$(go env CGO_ENABLED)" == 1 ]] || { skip golang "cgo is off; it needs a C compiler"; return 1; }
}

# build_python [package...]: more packages to install, from PyPI
build_python() {
  echo "== python"
  "$root/scripts/wrappers/python/build.sh"
  python3 -m venv "$examples/python/.venv"
  local bin="$examples/python/.venv/bin"
  [[ -d "$bin" ]] || bin="$examples/python/.venv/Scripts"
  local pip=("$bin/python" -m pip install --quiet --disable-pip-version-check)
  # On its own and without an index, so that it can only be the one built here.
  "${pip[@]}" --no-cache-dir --no-index --find-links "$work/dist/wrappers/python" libcomb
  [[ $# -eq 0 ]] || "${pip[@]}" "$@"
  server=("$bin/python" "$examples/python/server.py")
}

build_node() { build_npm node; }
build_wasm() { build_npm wasm; }
build_npm() {
  echo "== $1"
  "$root/scripts/wrappers/$1/build.sh"
  (cd "$examples/$1" &&
    npm install --install-links --offline="$offline" --no-audit --no-fund --loglevel=error)
  server=("$(real_node)" "$examples/$1/server.js")
}

# The program itself. Version managers such as Volta put one in front that starts it
# as another process, which would go on running when the first is killed.
real_node() { node -p process.execPath; }

build_rust() {
  echo "== rust"
  "$root/scripts/wrappers/rust/build.sh"
  (cd "$examples/rust" &&
    CARGO_NET_OFFLINE="$offline" CARGO_TARGET_DIR=target cargo build --release --quiet)
  server=("$examples/rust/target/release/$(sed -n 's/^name = "\(.*\)"$/\1/p' "$examples/rust/Cargo.toml")")
}

# No Go example has dependencies, so this is always offline.
build_golang() {
  echo "== golang"
  "$root/scripts/wrappers/golang/build.sh"
  # -a because Go does not notice that a C library has changed.
  (cd "$examples/golang" && GOPROXY=off GOTOOLCHAIN=local go build -a -o server .)
  server=("$examples/golang/server")
}

pass() { echo "PASSED $1"; passed+=("$1"); }
fail() { echo "FAILED $1" >&2; failed+=("$1"); }
skip() { echo "SKIPPED $1: $2"; skipped+=("$1 ($2)"); }

report() {
  echo "== $1"
  # The odd expansion is for bash 3.2, where an empty array counts as unset.
  list "passed: " ${passed[@]+"${passed[@]}"}
  list "failed: " ${failed[@]+"${failed[@]}"}
  list "skipped:" ${skipped[@]+"${skipped[@]}"}
  [[ ${#failed[@]} -eq 0 && ${#passed[@]} -gt 0 ]]
}

# list <heading> <item...>
list() {
  local heading="$1" separator=" "
  shift
  printf '%s' "$heading"
  [[ $# -gt 0 ]] || printf ' none'
  while [[ $# -gt 0 ]]; do
    printf '%s%s' "$separator" "$1"
    separator=", "
    shift
  done
  echo
}
