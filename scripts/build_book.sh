#!/usr/bin/env bash
# Build the guide into book/book/. Deployment is the Pages workflow
# (.github/workflows/book.yml), which runs this same script.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
"$root/scripts/render_diagrams.sh"
mdbook build "$root/book"
