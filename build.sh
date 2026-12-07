#!/bin/bash
# Builds Kontext, installs it to /Applications (quitting the running copy) and launches it.
set -euo pipefail
cd "$(dirname "$0")"
CACHE="$HOME/may/app/swift-module-cache"
mkdir -p "$CACHE"
swift build -c release --product Kontext -Xswiftc -module-cache-path -Xswiftc "$CACHE"

STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
APP="$STAGE/Kontext.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/Kontext "$APP/Contents/MacOS/Kontext"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

# A stable identity keeps macOS's folder-access permissions across rebuilds (ad hoc signatures
# change every build). Uses a local signing certificate named "Kontext Local Signing" if the login
# keychain has one; falls back to ad hoc.
if security find-identity -p codesigning | grep -q '"Kontext Local Signing"'; then
    codesign --force --sign "Kontext Local Signing" "$APP"
else
    codesign --force --sign - "$APP"
fi

pkill -x Kontext 2>/dev/null || true
sleep 0.5
rm -rf /Applications/Kontext.app
cp -R "$APP" /Applications/Kontext.app
echo "Installed /Applications/Kontext.app"
open /Applications/Kontext.app
