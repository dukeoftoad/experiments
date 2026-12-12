#!/usr/bin/env sh
set -eu

if ! command -v ares-package >/dev/null 2>&1; then
  echo "ares-package not found. Install the maintained LG CLI: npm install -g @webos-tools/cli" >&2
  exit 1
fi
if ! command -v ares-config >/dev/null 2>&1; then
  echo "ares-config not found. Reinstall @webos-tools/cli and ensure its bin directory is on PATH." >&2
  exit 1
fi

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
DEFAULT_OUT="$(dirname "$ROOT")/dist"
OUT_DIR=${1:-"$DEFAULT_OUT"}
mkdir -p "$OUT_DIR"
case "$OUT_DIR" in
  /*) ;;
  *) OUT_DIR="$(CDPATH= cd -- "$OUT_DIR" && pwd)" ;;
esac

ares-config --profile tv
rm -f "$OUT_DIR"/com.mornye.musicplayer_*.ipk

# Package from a clean staging directory so docs and build scripts are never
# installed on the TV. Only these five files belong in the runtime app.
STAGING=$(mktemp -d)
trap 'rm -rf "$STAGING"' EXIT
cp "$ROOT/appinfo.json" "$ROOT/index.html" "$ROOT/player.js" "$ROOT/icon.png" "$ROOT/largeIcon.png" "$STAGING/"

ares-package --no-minify --outdir "$OUT_DIR" "$STAGING"

IPK=$(find "$OUT_DIR" -maxdepth 1 -type f -name 'com.mornye.musicplayer_*.ipk' -print | head -n 1)
if [ -z "$IPK" ] || [ ! -s "$IPK" ]; then
  echo "LG CLI did not produce the expected IPK file in $OUT_DIR" >&2
  exit 1
fi
ares-package --info "$IPK"
printf 'Built IPK: %s\n' "$IPK"
