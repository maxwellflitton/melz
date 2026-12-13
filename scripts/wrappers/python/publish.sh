#!/usr/bin/env bash
# Upload what build.sh made to PyPI. A dry run unless given --upload.
#
#   scripts/wrappers/python/publish.sh                  # check and list only
#   PYPI_TOKEN=pypi-... scripts/wrappers/python/publish.sh --upload
#   ... publish.sh --upload --repository-url https://test.pypi.org/legacy/
set -euo pipefail

root="$(cd "$(dirname "$0")/../../.." && pwd)"
exec "${PYTHON:-python3}" -B "$root/scripts/wrappers/python/publish.py" \
  "$root/dist/wrappers/python" "$@"
