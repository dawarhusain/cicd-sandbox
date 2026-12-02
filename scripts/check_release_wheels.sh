#!/usr/bin/env bash
# PR check: the committed release wheel of each lib's CURRENT version must have exactly the same
# contents as a fresh CI build of the source (run scripts/build_wheels.sh first). Older releases are
# left alone: they were checked when they were cut.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
fail=0
for d in "$root"/libs/*/; do
  [ -d "$d/releases" ] || continue
  lib="$(basename "$d")"
  ver="$(sed -nE 's/^version *= *"([^"]+)".*/\1/p' "$d/pyproject.toml")"
  rel="$d/releases/$lib-$ver-py3-none-any.whl"
  built="$d/dist/$lib-$ver-py3-none-any.whl"
  if python3 "$root/scripts/wheel_digest.py" "$rel" "$built"; then
    echo "ok $lib $ver: release matches CI build"
  else
    echo "FAIL $lib $ver: committed release differs from CI build"
    fail=1
  fi
done
exit $fail
