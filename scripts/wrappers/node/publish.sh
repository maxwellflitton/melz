#!/usr/bin/env bash
# Build the npm packages and publish them. A dry run unless told otherwise.
#
#   scripts/wrappers/node/publish.sh             # show what would be published
#   scripts/wrappers/node/publish.sh --publish   # publish; needs `npm login`
#
# The platform packages go first, so that the main package never names one that
# does not exist. Versions already on npm are skipped, so a run that stopped
# half way can be repeated.
set -euo pipefail

publish=false
case "${1:-}" in
  "") ;;
  --publish) publish=true ;;
  *) echo "usage: $0 [--publish]" >&2; exit 2 ;;
esac

root="$(cd "$(dirname "$0")/../../.." && pwd)"
"$root/scripts/wrappers/node/build.sh"

cd "$root/dist/node"
main="$(node -p "require('$root/core_wrappers/node/package.json').name")"
version="$(node -p "require('./packages/$main/package.json').version")"
platforms="$(node -p "Object.keys(require('./packages/$main/package.json').optionalDependencies).join('\n')")"

for name in $platforms "$main"; do
  file="${name#@}"
  tarball="./tarballs/${file//\//-}-$version.tgz"
  if ! $publish; then
    npm publish --dry-run --access public "$tarball"
  elif [[ "$(npm view "$name@$version" version 2>/dev/null)" == "$version" ]]; then
    echo "$name@$version is already published"
  else
    npm publish --access public "$tarball"
  fi
done
$publish || echo "Dry run: nothing was published."
