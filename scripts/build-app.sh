#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if pgrep -f 'build/Jarvis[.]app/Contents/MacOS/Jarvis' >/dev/null; then
  echo "Quit Jarvis first" >&2
  exit 1
fi
BUNDLE_ID=${JARVIS_BUNDLE_ID:-net.nickdidit.jarvis}
if [[ ! $BUNDLE_ID =~ ^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$ ]]; then
  echo "Use a reverse DNS name for JARVIS_BUNDLE_ID" >&2
  exit 1
fi
mode=release
if [[ ${1:-} == --debug ]]; then mode=debug; fi
/usr/bin/swift build -c "$mode" --product Jarvis
bin=$(/usr/bin/swift build -c "$mode" --show-bin-path)
app=build/Jarvis.app
tmp=$app.tmp
old=$app.old
mkdir -p build
if [[ -e $old ]]; then echo "Previous backup still present. Inspect $old." >&2; exit 1; fi
mkdir "$tmp"
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/Contents/"{MacOS,Resources}
cp "$bin/Jarvis" "$tmp/Contents/MacOS/"
info=$tmp/Contents/Info.plist
cp Resources/Info.plist "$info"
printf 'APPL????' > "$tmp/Contents/PkgInfo"
plutil -replace CFBundleIdentifier -string "$BUNDLE_ID" "$info"
plutil -replace CFBundleShortVersionString -string "$(cat VERSION)" "$info"
plutil -replace CFBundleVersion -string "$(git rev-list --count HEAD)" "$info"
plutil -lint "$info"
ID=${JARVIS_SIGN_ID:-}
sign=(--force --options runtime --identifier "$BUNDLE_ID" --entitlements Resources/Jarvis.entitlements --timestamp=none)
if [[ -n "$ID" ]]; then
  echo "Signing with JARVIS_SIGN_ID"
else
  ID=$(security find-identity -v -p codesigning | awk '/"Apple Development:/ && !seen++ {print $2}')
  if [[ -n "$ID" ]]; then
    echo "Signing with Apple Development"
  else
    ID=$(./scripts/local-identity.sh)
    sign+=(--keychain "$HOME/Library/Keychains/jarvis-signing.keychain-db")
    echo "Signing with Jarvis Local Dev"
  fi
fi
if [[ -z "$ID" || "$ID" == "-" ]]; then echo "A persistent signing identity is required" >&2; exit 1; fi
codesign "${sign[@]}" --sign "$ID" "$tmp"
codesign --verify --strict --verbose=2 "$tmp"
signature=$(codesign -d --verbose=2 "$tmp" 2>&1)
if [[ ! $signature =~ flags=0x[0-9a-f]+\([^\)]*runtime ]]; then
  echo "Hardened runtime is missing from the signature" >&2
  exit 1
fi
req=$(codesign -d -r- "$tmp" 2>&1 | grep '^designated =>')
record=build/.designated-requirement
if [[ -f $record && $(cat "$record") != "$req" ]]; then
  echo "Designated requirement changed, permissions will be asked again" >&2
fi
if [[ -e $app ]]; then mv "$app" "$old"; fi
if ! mv "$tmp" "$app"; then
  if [[ -e $old ]]; then mv "$old" "$app"; fi
  exit 1
fi
printf '%s\n' "$req" > "$record"
rm -rf "$old"
echo "open build/Jarvis.app"
