#!/bin/bash
# Produce dist/MarkDownGo-<version>-arm64.dmg from the Release build (ad-hoc signed, unnotarized).
# The volume holds the app plus an Applications folder shortcut, the usual macOS drag-to-install shape.
set -euo pipefail
APP="build/Build/Products/Release/MarkDownGo.app"
[ -d "$APP" ] || { echo "missing $APP — run make build first"; exit 1; }
VERSION=$(plutil -extract CFBundleShortVersionString raw "$APP/Contents/Info.plist")
EXT_VERSION=$(plutil -extract CFBundleShortVersionString raw "$APP/Contents/PlugIns/MarkDownGoQuickLook.appex/Contents/Info.plist")
EXPECTED="${1:-$VERSION}"
if [[ "${GITHUB_REF:-}" == refs/tags/v* ]]; then EXPECTED="${GITHUB_REF#refs/tags/v}"; fi
if [[ "$VERSION" != "$EXPECTED" || "$EXT_VERSION" != "$VERSION" ]]; then
  echo "version mismatch: expected=$EXPECTED app=$VERSION quicklook=$EXT_VERSION" >&2
  exit 1
fi
OUT="dist/MarkDownGo-${VERSION}-arm64.dmg"

STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
cp -R "$APP" "$STAGE/MarkDownGo.app"
ln -s /Applications "$STAGE/Applications"

mkdir -p dist
rm -f "$OUT"
hdiutil create -volname MarkDownGo -srcfolder "$STAGE" -ov -format UDZO "$OUT" >/dev/null
echo "$OUT"
