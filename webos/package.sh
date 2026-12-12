#!/usr/bin/env sh
set -eu
if ! command -v ares-package >/dev/null 2>&1; then
  echo "ares-package not found. Install @webos-tools/cli with npm install -g @webos-tools/cli." >&2
  exit 1
fi
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
OUT_DIR=${1:-"$(dirname "$ROOT")/dist"}
mkdir -p "$OUT_DIR"
ares-package --no-minify --outdir "$OUT_DIR" "$ROOT"
