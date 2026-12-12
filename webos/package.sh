#!/usr/bin/env sh
set -eu
if ! command -v ares-package >/dev/null 2>&1; then
  echo "ares-package not found. Install the LG webOS TV CLI first." >&2
  exit 1
fi
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
cd "$ROOT"
ares-package .
