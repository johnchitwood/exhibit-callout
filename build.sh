#!/bin/bash
# Builds "Exhibit Callout.app" into ./build
#   VERSION=1.2.0 ./build.sh     stamps that version into the app (the release workflow does this)
#   UNIVERSAL=1 ./build.sh       builds for both Apple Silicon and Intel Macs
set -euo pipefail
cd "$(dirname "$0")"
if [ "${UNIVERSAL:-0}" = "1" ]; then
  swift build -c release --arch arm64 --arch x86_64
  BIN="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/ExhibitCallout"
else
  swift build -c release
  BIN=".build/release/ExhibitCallout"
fi
APP="build/Exhibit Callout.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/"
cp Info.plist "$APP/Contents/"
if [ -n "${VERSION:-}" ]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$APP/Contents/Info.plist"
  BUILD_NUM="$(git rev-list --count HEAD 2>/dev/null || echo 1)"
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUM" "$APP/Contents/Info.plist"
fi
[ -f AppIcon.icns ] && cp AppIcon.icns "$APP/Contents/Resources/"
codesign --force --deep -s - "$APP"
echo "Built: $(pwd)/$APP"
