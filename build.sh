#!/bin/bash
# Builds "Exhibit Callout.app" into ./build
set -euo pipefail
cd "$(dirname "$0")"
swift build -c release
APP="build/Exhibit Callout.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/ExhibitCallout "$APP/Contents/MacOS/"
cp Info.plist "$APP/Contents/"
[ -f AppIcon.icns ] && cp AppIcon.icns "$APP/Contents/Resources/"
codesign --force --deep -s - "$APP"
echo "Built: $(pwd)/$APP"
