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

# Always publish one stable filename, independent of appinfo.json version.
FINAL_IPK="$OUT_DIR/mornye-music-webos.ipk"
rm -f "$FINAL_IPK"

STAGING=$(mktemp -d)
BUILD_DIR=$(mktemp -d "$OUT_DIR/.mornye-ipk.XXXXXX")
trap 'rm -rf "$STAGING" "$BUILD_DIR"' EXIT

# Package only runtime assets. Never include docs, workflows or build scripts.
cp "$ROOT/appinfo.json" "$ROOT/index.html" "$ROOT/player.js" "$ROOT/icon.png" "$ROOT/largeIcon.png" "$ROOT/splash.png" "$STAGING/"

ares-package --no-minify --outdir "$BUILD_DIR" "$STAGING"

SOURCE_IPK=$(find "$BUILD_DIR" -maxdepth 1 -type f -name 'com.mornye.musicplayer_*.ipk' -print | head -n 1)
if [ -z "$SOURCE_IPK" ] || [ ! -s "$SOURCE_IPK" ]; then
  echo "LG CLI did not produce a valid Mornye Music IPK in $BUILD_DIR" >&2
  exit 1
fi

cp "$SOURCE_IPK" "$FINAL_IPK"
test -s "$FINAL_IPK"
ares-package --info "$FINAL_IPK"
printf 'Built IPK: %s\n' "$FINAL_IPK"
