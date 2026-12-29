#!/bin/bash
# Builds "AI Watch.app" into ./dist. Pass --install to copy it to /Applications and start it.
set -euo pipefail
cd "$(dirname "$0")"
APP="dist/AI Watch.app"
rm -rf dist && mkdir -p "$APP/Contents/MacOS"
# Universal: Apple silicon and Intel.
for ARCH in arm64 x86_64; do
    swiftc -O -swift-version 5 -target "$ARCH-apple-macos14.0" Sources/AIWatch/*.swift -o "dist/AIWatch-$ARCH"
done
lipo -create dist/AIWatch-arm64 dist/AIWatch-x86_64 -output "$APP/Contents/MacOS/AIWatch"
rm dist/AIWatch-arm64 dist/AIWatch-x86_64
cp Info.plist "$APP/Contents/Info.plist"
mkdir -p "$APP/Contents/Resources" && cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
codesign --force --sign - "$APP"
"$APP/Contents/MacOS/AIWatch" --selftest
if [[ "${1:-}" == "--install" ]]; then
    DEST="/Applications/AI Watch.app"
    pkill -x AIWatch 2>/dev/null || true
    rm -rf "$DEST" && cp -R "$APP" "$DEST"
    open "$DEST"
    echo "Installed and started: $DEST"
fi
