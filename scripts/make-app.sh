#!/bin/bash
# Builds "Mecres Resource Monitor.app" in ./build.
#   scripts/make-app.sh              native build for this Mac
#   scripts/make-app.sh --universal  Apple silicon + Intel (needs full Xcode)
# Optional: VERSION=2026.12.19 BUILD_NUMBER=0 MRM_SEMGREP_DATE="19 Dec 2026"
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${VERSION:-2026.12.19}"
BUILD_NUMBER="${BUILD_NUMBER:-0}"
if ! [[ "$VERSION" =~ ^[0-9]{4}\.[0-9]{2}\.[0-9]{2}$ ]]; then
  echo "VERSION must look like 2026.12.19" >&2; exit 1
fi
BUNDLE_VERSION="$(echo "$VERSION" | tr -d .)$(printf '%02d' "$BUILD_NUMBER")"

ARCHS=()
if [[ "${1:-}" == "--universal" ]]; then ARCHS=(--arch arm64 --arch x86_64); fi

swift build -c release ${ARCHS[@]+"${ARCHS[@]}"}
BIN_DIR="$(swift build -c release ${ARCHS[@]+"${ARCHS[@]}"} --show-bin-path)"

APP="build/Mecres Resource Monitor.app"
rm -rf "build/Mecres Resource Monitor.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/ResourceMonitor" "$APP/Contents/MacOS/ResourceMonitor"
# The Mecres app icon (from branding/signature-rings/svg/signature-rings-icon-macos.svg).
cp scripts/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
sed -e "s/__VERSION__/$VERSION/" -e "s/__BUILD__/$BUNDLE_VERSION/" \
    -e "s/__SCAN_DATE__/${MRM_SEMGREP_DATE:-}/" scripts/Info.plist > "$APP/Contents/Info.plist"
# Ad-hoc signature so macOS will run it on this Mac. Releases for other
# people need a Developer ID signature and notarization instead.
codesign --force --sign - "$APP"
echo "Built: $APP"
