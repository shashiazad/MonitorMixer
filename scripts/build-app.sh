#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/module-cache .build/cache dist
export CLANG_MODULE_CACHE_PATH="$PWD/.build/module-cache"
export SWIFTPM_MODULECACHE_OVERRIDE="$PWD/.build/module-cache"
args=()
if [[ "${1:-}" == "--universal" ]]; then
    args+=(--arch arm64 --arch x86_64)
elif [[ $# -gt 0 ]]; then
    echo "Usage: scripts/build-app.sh [--universal]" >&2
    exit 1
fi
swift build -c release --disable-sandbox --cache-path "$PWD/.build/cache" "${args[@]+"${args[@]}"}"
binary_dir=$(swift build -c release --disable-sandbox --cache-path "$PWD/.build/cache" "${args[@]+"${args[@]}"}" --show-bin-path)
app="$PWD/dist/MonitorMixer.app"
mkdir -p "$app/Contents/MacOS"
cp "$binary_dir/MonitorMixer" "$app/Contents/MacOS/MonitorMixer"
cp Packaging/Info.plist "$app/Contents/Info.plist"
mkdir -p "$app/Contents/Resources"
cp LICENSE "$app/Contents/Resources/LICENSE.txt"
extension="$app/Contents/PlugIns/MonitorMixerControls.appex"
mkdir -p "$extension/Contents/MacOS"
cp "$binary_dir/MonitorMixerControls" "$extension/Contents/MacOS/MonitorMixerControls"
cp Packaging/MonitorMixerControls-Info.plist "$extension/Contents/Info.plist"
# Ad-hoc signing is local integrity signing, not Developer ID signing or notarization.
/usr/bin/codesign --force --sign - --identifier org.monitormixer.MonitorMixer.Controls "$extension"
/usr/bin/codesign --force --sign - --identifier org.monitormixer.MonitorMixer "$app"
/usr/bin/codesign --verify --strict "$app"
echo "Built $app"
