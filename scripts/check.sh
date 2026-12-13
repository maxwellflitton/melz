#!/usr/bin/env bash
# Everything CI checks, in the same order. Run before saying something works.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
"$root/scripts/test.sh"
"$root/scripts/build_core.sh" desktop
"$root/scripts/build_book.sh"
