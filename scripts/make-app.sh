#!/bin/bash
# Builds "Mecres.Resource.Monitor.app" in ./build.
#   scripts/make-app.sh              native build for this Mac
#   scripts/make-app.sh --universal  Apple silicon + Intel (needs full Xcode)
# Optional: VERSION=2026.12.19 BUILD_NUMBER=0 MRM_SEMGREP_DATE="19 Dec 2026"
#           SPARKLE_PUBLIC_KEY=<base64 EdDSA public key> (without it the app
#           runs but doesn't update itself)
# Optional: SENTRY_DSN, POSTHOG_KEY, POSTHOG_HOST (crash reports and usage
# data; see docs/TELEMETRY.md). A local build takes them from
# ~/.mecres/resource-monitor-mac.env. Without them the app sends nothing.
set -euo pipefail
cd "$(dirname "$0")/.."

# Only the release workflow gives a version. Any other build is marked as ours.
RELEASE=$([[ -n "${VERSION:-}" ]] && echo true || echo false)
VERSION="${VERSION:-2026.12.19}"
source scripts/local-keys.sh
load_local_keys "$RELEASE" "$HOME/.mecres/resource-monitor-mac.env"
BUILD_NUMBER="${BUILD_NUMBER:-0}"
if ! [[ "$VERSION" =~ ^[0-9]{4}\.[0-9]{2}\.[0-9]{2}$ ]]; then
  echo "VERSION must look like 2026.12.19" >&2; exit 1
fi
if ! [[ "$BUILD_NUMBER" =~ ^[0-9]{1,2}$ ]]; then
  echo "BUILD_NUMBER must be 0 to 99" >&2; exit 1
fi
BUNDLE_VERSION="$(echo "$VERSION" | tr -d .)$(printf '%02d' "$((10#$BUILD_NUMBER))")"
SPARKLE_PUBLIC_KEY="${SPARKLE_PUBLIC_KEY:-}"
if ! [[ "$SPARKLE_PUBLIC_KEY" =~ ^[A-Za-z0-9+/=]*$ ]]; then
  echo "SPARKLE_PUBLIC_KEY must be base64" >&2; exit 1
fi

ARCHS=()
if [[ "${1:-}" == "--universal" ]]; then ARCHS=(--arch arm64 --arch x86_64); fi

swift build -c release ${ARCHS[@]+"${ARCHS[@]}"}
BIN_DIR="$(swift build -c release ${ARCHS[@]+"${ARCHS[@]}"} --show-bin-path)"

APP="build/Mecres.Resource.Monitor.app"
rm -rf "build/Mecres.Resource.Monitor.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
cp "$BIN_DIR/ResourceMonitor" "$APP/Contents/MacOS/Mecres.Resource.Monitor"
# The Mecres app icon (from branding/signature-rings/svg/signature-rings-icon-macos.svg).
cp scripts/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# Translations: i18n/<tag>.json in Resources/i18n (the app reads them), and an
# empty <tag>.lproj per language so macOS knows the app is localized, offers
# the per-app language and lays AppKit out right to left for ar, he, fa, ur.
# Everything goes under Contents/Resources: nothing at the .app root, so the
# signature stays valid.
mkdir -p "$APP/Contents/Resources/i18n"
for f in i18n/*.json; do
  [[ -e "$f" ]] || continue
  [[ "$(basename "$f")" == "source.json" ]] && continue
  cp "$f" "$APP/Contents/Resources/i18n/"
done
# The first column of each row: ["en","English",...].
TAGS="$(sed -n 's/^ *\["\([^"]*\)".*/\1/p' scripts/i18n-languages.json)"
if [[ "$(echo "$TAGS" | wc -w | tr -d ' ')" != "50" ]]; then echo "expected 50 languages in scripts/i18n-languages.json" >&2; exit 1; fi
for tag in $TAGS; do
  if ! [[ "$tag" =~ ^[A-Za-z]{2,3}(-[A-Za-z0-9]{2,4})?$ ]]; then echo "bad language tag: $tag" >&2; exit 1; fi
  mkdir -p "$APP/Contents/Resources/$tag.lproj"
  : > "$APP/Contents/Resources/$tag.lproj/InfoPlist.strings"
done
sed -e "s/__VERSION__/$VERSION/" -e "s/__BUILD__/$BUNDLE_VERSION/" \
    -e "s/__SCAN_DATE__/${MRM_SEMGREP_DATE:-}/" -e "s|__SPARKLE_PUBLIC_KEY__|$SPARKLE_PUBLIC_KEY|" \
    scripts/Info.plist > "$APP/Contents/Info.plist"
# Keys go in with plutil, which takes each value as one plain string, so no
# character in a key can change the file. The app checks their format and
# turns that half off if one is malformed.
plutil -replace MecresSentryDSN -string "${SENTRY_DSN:-}" "$APP/Contents/Info.plist"
plutil -replace MecresPostHogKey -string "${POSTHOG_KEY:-}" "$APP/Contents/Info.plist"
plutil -replace MecresPostHogHost -string "${POSTHOG_HOST:-}" "$APP/Contents/Info.plist"
plutil -replace MecresRelease -bool "$RELEASE" "$APP/Contents/Info.plist"
for k in SENTRY_DSN POSTHOG_KEY; do
  if [[ -n "${!k:-}" ]]; then echo "$k: built in"; else echo "$k: not set (that part sends nothing)"; fi
done
# Sparkle (automatic updates). SwiftPM checks the download's checksum.
SPARKLE="$(find .build/artifacts -type d -path '*Sparkle.xcframework/macos-*/Sparkle.framework' -prune | head -n 1)"
if [[ -z "$SPARKLE" ]]; then echo "Sparkle.framework not found in .build/artifacts" >&2; exit 1; fi
ditto "$SPARKLE" "$APP/Contents/Frameworks/Sparkle.framework"
if ! otool -l "$APP/Contents/MacOS/Mecres.Resource.Monitor" | grep -q "@executable_path/../Frameworks"; then
  install_name_tool -add_rpath "@executable_path/../Frameworks" "$APP/Contents/MacOS/Mecres.Resource.Monitor"
fi
# Ad-hoc signature so macOS will run it on this Mac. Releases for other
# people need a Developer ID signature and notarization instead.
# Sparkle's helpers are signed first, then the app around them.
codesign --force --deep --sign - "$APP/Contents/Frameworks/Sparkle.framework"
codesign --force --sign - "$APP"
echo "Built: $APP"
