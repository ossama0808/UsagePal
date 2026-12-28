#!/bin/bash
# Builds dist/UsagePal.app and dist/UsagePal-<version>.dmg.
#   scripts/build.sh [version]
# For a local update test: FEED_URL=http://127.0.0.1:8000/appcast.xml scripts/build.sh 0.0.1
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="${1:-$(cat VERSION)}"
FEED="${FEED_URL:-https://github.com/ossama0808/UsagePal/releases/latest/download/appcast.xml}"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Version must look like 1.2.3" >&2; exit 1; }
OUT="${OUT:-dist}"; APP="$OUT/UsagePal.app"

swift build -c release --arch arm64 --arch x86_64
BIN="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)"

rm -rf "$APP"; mkdir -p "$APP/Contents/"{MacOS,Resources,Frameworks}
cp "$BIN/UsagePal" "$APP/Contents/MacOS/"
SPARKLE="$(find .build/artifacts -type d -name Sparkle.framework -path '*macos*' | head -1)"
ditto "$SPARKLE" "$APP/Contents/Frameworks/Sparkle.framework"
# Only sandboxed apps need Sparkle's XPC services.
rm -rf "$APP/Contents/Frameworks/Sparkle.framework/XPCServices" "$APP/Contents/Frameworks/Sparkle.framework/Versions/B/XPCServices"
[ -f Resources/AppIcon.icns ] || { T="$(mktemp -d)"; swift scripts/icon.swift "$T/i.iconset"; iconutil -c icns "$T/i.iconset" -o Resources/AppIcon.icns; rm -rf "$T"; }
cp Resources/AppIcon.icns "$APP/Contents/Resources/"
mkdir -p "$APP/Contents/Resources/notes"; cp notes/*.md "$APP/Contents/Resources/notes/"
cp LICENSE "$APP/Contents/Resources/LICENSE.txt"
cp .build/checkouts/Sparkle/LICENSE "$APP/Contents/Resources/Sparkle-LICENSE.txt"

P="$APP/Contents/Info.plist"
cp Resources/Info.plist "$P"
plutil -replace CFBundleShortVersionString -string "$VERSION" "$P"
plutil -replace CFBundleVersion -string "$VERSION" "$P"
plutil -replace SUFeedURL -string "$FEED" "$P"
[ -z "${BUNDLE_ID:-}" ] || plutil -replace CFBundleIdentifier -string "$BUNDLE_ID" "$P"
[ -z "${PUBLIC_KEY:-}" ] || plutil -replace SUPublicEDKey -string "$PUBLIC_KEY" "$P"
[[ "$FEED" == http://127.0.0.1* ]] && plutil -replace NSAppTransportSecurity -json '{"NSAllowsLocalNetworking":true}' "$P"

# Ad-hoc signatures (no Apple certificate), inside out.
F="$APP/Contents/Frameworks/Sparkle.framework"
for x in "$F/Versions/B/Autoupdate" "$F/Versions/B/Updater.app" "$F" "$APP"; do codesign --force --sign - "$x"; done
codesign --verify --deep --strict "$APP"

if [ -z "${NO_DMG:-}" ]; then
  T="$(mktemp -d)"; ditto "$APP" "$T/UsagePal.app"; ln -s /Applications "$T/Applications"
  cp Resources/OpenFirst.txt "$T/How to open UsagePal.txt"
  rm -f "$OUT/UsagePal-$VERSION.dmg"
  hdiutil create -quiet -volname UsagePal -srcfolder "$T" -format UDZO "$OUT/UsagePal-$VERSION.dmg"
  rm -rf "$T"
fi
echo "Built $APP $VERSION"
