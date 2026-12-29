#!/bin/bash
# Builds the app and wraps it in a disk image for sharing: dist/AIWatch-<version>.dmg
set -euo pipefail
cd "$(dirname "$0")"
./build.sh
VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Info.plist)
STAGE=$(mktemp -d)
cp -R "dist/AI Watch.app" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
cp INSTALL.txt "$STAGE/Read me first.txt"
DMG="dist/AIWatch-$VERSION.dmg"
rm -f "$DMG"
hdiutil create -volname "AI Watch $VERSION" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
rm -rf "$STAGE"
shasum -a 256 "$DMG"
