#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
if [[ "$(uname -m)" != arm64 ]]; then
  echo "Build Facecut on an Apple silicon Mac using a native Terminal." >&2
  exit 1
fi
mkdir -p .build
app=".build/Facecut.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Info.plist "$app/Contents/"
cp Resources/Facecut.icns "$app/Contents/Resources/"
xcrun swiftc -swift-version 5 -O -target arm64-apple-macos14.0 \
  -module-cache-path "$PWD/.build/modules" Sources/*.swift -o "$app/Contents/MacOS/Facecut"
# Synced folders can attach Finder metadata to a new bundle before signing.
xattr -dr com.apple.FinderInfo "$app" 2>/dev/null || true
codesign --force --sign - "$app"
codesign --verify --strict "$app"
echo "Built $PWD/$app"
if [[ "${1:-}" == --run ]]; then open "$app"; fi
