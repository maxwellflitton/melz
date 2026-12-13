#!/usr/bin/env bash
# For GitHub Actions: download the pinned Zig and put it on PATH.
set -euo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
source "$root/scripts/targets.sh"

case "$(uname -s)_$(uname -m)" in
  Linux_x86_64) host=x86_64-linux ;;
  Darwin_arm64) host=aarch64-macos ;;
  *) echo "error: no Zig download chosen for $(uname -sm)" >&2; exit 1 ;;
esac
name="zig-$host-$ZIG_VERSION"
curl -fsSL "https://ziglang.org/download/$ZIG_VERSION/$name.tar.xz" | tar -xJ -C "$HOME"
echo "$HOME/$name" >> "${GITHUB_PATH:?only for GitHub Actions}"
