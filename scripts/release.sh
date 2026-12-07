#!/bin/bash
# Builds a universal (Apple silicon + Intel) Kontext.app for a GitHub release and zips it to
# .build/dist/Kontext-<version>.zip. The version comes from Resources/Info.plist.
# The app is signed ad hoc: a local certificate means nothing on other Macs.
set -euo pipefail
cd "$(dirname "$0")/.."
CACHE="$HOME/may/app/swift-module-cache"
mkdir -p "$CACHE"
VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Resources/Info.plist)

for arch in arm64 x86_64; do
    swift build -c release --product Kontext --triple "$arch-apple-macosx14.0" \
        -Xswiftc -module-cache-path -Xswiftc "$CACHE"
done

STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
APP="$STAGE/Kontext.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
lipo -create .build/arm64-apple-macosx/release/Kontext .build/x86_64-apple-macosx/release/Kontext \
     -output "$APP/Contents/MacOS/Kontext"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
codesign --force --sign - "$APP"

mkdir -p .build/dist
ZIP=".build/dist/Kontext-$VERSION.zip"
rm -f "$ZIP"
ditto -c -k --norsrc --noextattr --noacl --keepParent "$APP" "$ZIP"
echo "Built $ZIP ($(lipo -archs "$APP/Contents/MacOS/Kontext"))"
