#!/usr/bin/env bash
set -euo pipefail

APP_PATH="${1:?Usage: package-dmg.sh <path-to-DriftWall.app> <output.dmg>}"
OUT_DMG="${2:?Usage: package-dmg.sh <path-to-DriftWall.app> <output.dmg>}"

if [[ ! -d "$APP_PATH" ]]; then
  echo "App bundle not found: $APP_PATH" >&2
  exit 1
fi

STAGING="$(mktemp -d "${TMPDIR:-/tmp}/driftwall-dmg.XXXXXX")"
trap 'rm -rf "$STAGING"' EXIT

APP_NAME="$(basename "$APP_PATH")"
ditto "$APP_PATH" "$STAGING/$APP_NAME"
ln -s /Applications "$STAGING/Applications"

rm -f "$OUT_DMG"
mkdir -p "$(dirname "$OUT_DMG")"
hdiutil create \
  -volname "DriftWall" \
  -srcfolder "$STAGING" \
  -ov \
  -format UDZO \
  "$OUT_DMG"

shasum -a 256 "$OUT_DMG"
