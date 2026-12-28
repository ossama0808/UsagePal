#!/bin/bash
# Builds the version in VERSION and its signed update feed into dist/release. Publishes nothing.
set -euo pipefail
cd "$(dirname "$0")/.."
V="$(cat VERSION)"; R="dist/release"; REPO="${REPO:-ossama0808/UsagePal}"
swift test
scripts/build.sh "$V"
rm -rf "$R"; mkdir -p "$R"; cp "dist/UsagePal-$V.dmg" "$R/"
# The private key stays in this Mac's Keychain. Back it up: without it, installed copies can't be updated.
.build/artifacts/sparkle/Sparkle/bin/generate_appcast --account UsagePal --maximum-deltas 0 \
  --download-url-prefix "https://github.com/$REPO/releases/download/v$V/" "$R"
grep -q 'sparkle:edSignature' "$R/appcast.xml" || { echo "The feed isn't signed" >&2; exit 1; }
echo "Ready. To publish:"
echo "  gh release create v$V $R/UsagePal-$V.dmg $R/appcast.xml --repo $REPO --title 'UsagePal $V' --generate-notes"
