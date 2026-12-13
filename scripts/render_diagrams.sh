#!/usr/bin/env bash
# Render book/diagrams/*.dot to PNGs the book embeds. Commit both.
set -euo pipefail

cd "$(dirname "$0")/../book"
out="src/img/diagrams"
mkdir -p "$out"

shopt -s nullglob
for src in diagrams/*.dot; do
  name="$(basename "${src%.dot}")"
  dot -Tpng -Gdpi=160 "$src" -o "$out/$name.png"
  echo "rendered book/$out/$name.png"
done
