#!/usr/bin/env bash
# Run one script of every wrapper that has it.
#
#   scripts/release/run_wrappers.sh test | build
#
# A wrapper without the script is skipped with a message. swift_ios needs a Mac
# and is skipped elsewhere.
set -euo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
action="${1:-}"
case "$action" in
  test|build) ;;
  *) echo "usage: $0 test|build" >&2; exit 2 ;;
esac

for directory in "$root"/core_wrappers/*/; do
  name="$(basename "$directory")"
  script="scripts/wrappers/$name/$action.sh"
  if [[ ! -f "$root/$script" ]]; then
    echo "SKIPPED $name: $script does not exist yet"
  elif [[ "$name" == swift_ios && "$(uname -s)" != Darwin ]]; then
    echo "SKIPPED $name: needs macOS"
  else
    echo "== $script"
    "$root/$script"
  fi
done
