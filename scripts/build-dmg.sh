#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
ditto build/Jarvis.app "$stage/Jarvis.app"
ln -s /Applications "$stage/Applications"
hdiutil create -volname "Jarvis" -srcfolder "$stage" -ov -format UDZO build/Jarvis.dmg
hdiutil verify build/Jarvis.dmg
echo "open build/Jarvis.dmg"
