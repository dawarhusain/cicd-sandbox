#!/usr/bin/env bash
# Build every libs/*/ into libs/*/dist/*.whl. Terraform keys the S3 upload on a hash of the lib SOURCE, so rebuilt wheel bytes never cause a plan diff.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
for d in "$root"/libs/*/; do
  rm -rf "$d/dist"
  python3 -m pip wheel --no-deps -q -w "$d/dist" "$d"
done
ls "$root"/libs/*/dist/
