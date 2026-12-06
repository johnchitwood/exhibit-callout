#!/bin/bash
# Builds "Exhibit Callout.app" into ./build
#   VERSION=1.2.0 ./build.sh     stamps that version into the app (the release workflow does this)
#   UNIVERSAL=1 ./build.sh       builds for both Apple Silicon and Intel Macs
#   SIGN_IDENTITY="Developer ID Application: Name (TEAMID)" ./build.sh
#                                signs with your Developer ID (hardened runtime + secure timestamp)
#   NOTARY_PROFILE=exhibit-callout  also notarizes and staples (profile made once with
#                                `xcrun notarytool store-credentials exhibit-callout ...`)
#   Without SIGN_IDENTITY the app is ad-hoc signed, as before.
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
if [ -n "${SIGN_IDENTITY:-}" ]; then
  codesign --force --deep --options runtime --timestamp -s "$SIGN_IDENTITY" "$APP"
  codesign --verify --deep --strict --verbose=2 "$APP"
  if [ -n "${NOTARY_PROFILE:-}" ]; then
    ditto -c -k --keepParent "$APP" build/notarize.zip
    xcrun notarytool submit build/notarize.zip --keychain-profile "$NOTARY_PROFILE" ${NOTARY_KEYCHAIN:+--keychain "$NOTARY_KEYCHAIN"} --wait
    xcrun stapler staple "$APP"
    rm -f build/notarize.zip
  fi
else
  codesign --force --deep -s - "$APP"
fi
echo "Built: $(pwd)/$APP"
