#!/usr/bin/env bash
# Live-reloading preview of the guide.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
"$root/scripts/render_diagrams.sh"
mdbook serve "$root/book" --open
