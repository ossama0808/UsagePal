#!/bin/bash
# Proves that an installed copy updates itself, and refuses an update that was changed after signing.
# Uses a throwaway key and bundle id, so it never touches the release key or your installed copy.
set -euo pipefail
cd "$(dirname "$0")/.."
W="$(mktemp -d)"; ID=io.github.ossama0808.UsagePal.updatetest
cleanup() { pkill -f "$W" || true; for n in good bad; do defaults delete "$ID.$n" 2>/dev/null || true; done; rm -rf "$W"; }
trap cleanup EXIT
KEYS="$(swift -e 'import CryptoKit; import Foundation; let k = Curve25519.Signing.PrivateKey(); print(k.rawRepresentation.base64EncodedString(), k.publicKey.rawRepresentation.base64EncodedString())')"
echo "${KEYS% *}" > "$W/key"
for n in good bad; do
  [ $n = good ] && port=8761 || port=8762
  export BUNDLE_ID="$ID.$n" FEED_URL="http://127.0.0.1:$port/appcast.xml" PUBLIC_KEY="${KEYS#* }"
  mkdir -p "$W/$n/feed" "$W/$n/new"
  OUT="$W/$n" NO_DMG=1 scripts/build.sh 0.0.1 >/dev/null 2>&1
  OUT="$W/$n/new" scripts/build.sh 0.0.2 >/dev/null 2>&1
  mv "$W/$n/new/UsagePal-0.0.2.dmg" "$W/$n/feed/"
done
run() {
  local n=$1 port=$2 d="$W/$1" v=""
  .build/artifacts/sparkle/Sparkle/bin/generate_appcast --ed-key-file "$W/key" --maximum-deltas 0 --download-url-prefix "http://127.0.0.1:$port/" "$d/feed" >/dev/null 2>&1
  [ $n = good ] || printf 'x' | dd of="$d/feed/UsagePal-0.0.2.dmg" bs=1 seek=5000 conv=notrunc 2>/dev/null
  python3 -m http.server $port --bind 127.0.0.1 --directory "$d/feed" > "$d/http.log" 2>&1 & local h=$!
  "$d/UsagePal.app/Contents/MacOS/UsagePal" --demo > "$d/app.log" 2>&1 & local p=$!
  for _ in $(seq 20); do grep -q 'GET /UsagePal' "$d/http.log" && break; sleep 1; done
  sleep 5; kill -TERM $p 2>/dev/null || true  # the app turns this into a normal quit, which installs the update
  for _ in $(seq 12); do v="$(plutil -extract CFBundleShortVersionString raw "$d/UsagePal.app/Contents/Info.plist" 2>/dev/null || true)"; [ "$v" = 0.0.2 ] && break; sleep 1; done
  kill $h 2>/dev/null || true
  grep -q 'GET /UsagePal' "$d/http.log" || { echo "FAIL $n: the update was never downloaded"; return 1; }
  codesign --verify --deep --strict "$d/UsagePal.app" || return 1
  if [ $n = good ]; then [ "$v" = 0.0.2 ]; else [ "$v" = 0.0.1 ]; fi && echo "PASS $n: version is $v" || { echo "FAIL $n: version is $v"; return 1; }
}
run good 8761 & a=$!; run bad 8762 & b=$!
r=0; wait $a || r=1; wait $b || r=1; exit $r
