#!/bin/bash
# Build dist/MonitorMixer.app and wrap it in a distributable dist/MonitorMixer.dmg
# with a drag-to-Applications layout. Ad-hoc signed only: not Developer ID signed
# or notarized, so first launch needs right-click -> Open (see README).
#
#   scripts/build-dmg.sh            # universal (arm64 + x86_64), for release
#   scripts/build-dmg.sh native     # current architecture only, for local testing
set -euo pipefail
cd "$(dirname "$0")/.."

mode="${1:-universal}"
case "$mode" in
    universal) ./scripts/build-app.sh --universal ;;
    native)    ./scripts/build-app.sh ;;
    *) echo "Usage: scripts/build-dmg.sh [universal|native]" >&2; exit 1 ;;
esac

app="dist/MonitorMixer.app"
dmg="dist/MonitorMixer.dmg"
version=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$app/Contents/Info.plist" 2>/dev/null || echo "dev")
staging=$(mktemp -d)
trap 'rm -rf "$staging"' EXIT

cp -R "$app" "$staging/MonitorMixer.app"
ln -s /Applications "$staging/Applications"

rm -f "$dmg"
hdiutil create -volname "MonitorMixer $version" -srcfolder "$staging" \
    -fs HFS+ -format UDZO -ov "$dmg" >/dev/null
/usr/bin/codesign --force --sign - "$dmg"

echo "Built $dmg ($version)"
