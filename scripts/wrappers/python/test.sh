#!/usr/bin/env bash
# Test the Python wrapper three times: from the source tree, from the host's
# wheel in a fresh venv, and from the sdist (no bundled library) in another.
#
#   scripts/wrappers/python/test.sh
#
# PYTHON picks the interpreter (default python3).
set -euo pipefail

root="$(cd "$(dirname "$0")/../../.." && pwd)"
package="$root/core_wrappers/python"
dist="$root/dist/wrappers/python"
python="${PYTHON:-python3}"
export PYTHONDONTWRITEBYTECODE=1
export COMB_CONFORMANCE_DIR="$root/core/tests/conformance/cases"

"$root/scripts/build_core.sh" native
"$root/scripts/wrappers/python/build.sh"

case "$(uname -s)" in
  Darwin) library="$root/dist/core/native/lib/libcomb.dylib" ;;
  Linux)  library="$root/dist/core/native/lib/libcomb.so" ;;
  *)      library="$root/dist/core/native/bin/comb.dll" ;;
esac

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
# A copy, so that the installed runs cannot import the source tree.
cp -R "$package/tests" "$work/tests"

echo "== source tree"
(cd "$work" && PYTHONPATH="$package" COMB_LIBRARY_PATH="$library" \
  "$python" -m unittest discover -s tests)

# run_installed NAME EXPECT_BUNDLED [pip argument...]
run_installed() {
  local name="$1" bundled="$2" venv="$work/venv-$1"
  shift 2
  "$python" -m venv "$venv"
  local bin="$venv/bin"
  [[ -d "$bin" ]] || bin="$venv/Scripts"
  "$bin/python" -m pip install --quiet --disable-pip-version-check \
    --no-index --no-cache-dir --find-links "$dist" "$@" libcomb
  local env=(env -u PYTHONPATH -u COMB_LIBRARY_PATH "COMB_EXPECT_BUNDLED=$bundled")
  [[ "$bundled" == 1 ]] || env+=("COMB_LIBRARY_PATH=$library")
  echo "== installed: $name"
  (cd "$work" && "${env[@]}" "$bin/python" -m unittest discover -s tests)
}

run_installed wheel 1
run_installed sdist 0 --no-binary libcomb
