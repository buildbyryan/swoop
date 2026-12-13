#!/bin/bash
# Build a Release universal binary of Swoop, package it as .dmg and .zip, and
# print sha256 sums. Output goes to dist/ next to this script's parent.
#
#   scripts/release.sh            # build + package
#
# Prerequisites: Xcode 26+, xcodegen (brew install xcodegen), create-dmg is NOT
# required (uses hdiutil). Signing is ad-hoc ("-"), matching project.yml.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PROJ="$ROOT/Swoop"
DIST="$ROOT/dist"
DERIVED="$PROJ/.build-release"

cd "$PROJ"
xcodegen generate >/dev/null

echo "== build (Release, arm64 + x86_64) =="
xcodebuild -project Swoop.xcodeproj -scheme Swoop -configuration Release \
  -derivedDataPath "$DERIVED" \
  ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO \
  build 2>&1 | grep -E 'error:|warning: .*deprecated|BUILD (SUCCEEDED|FAILED)' || true

APP="$DERIVED/Build/Products/Release/Swoop.app"
[ -d "$APP" ] || { echo "no app at $APP"; exit 1; }

VERSION=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$APP/Contents/Info.plist")
BUILD=$(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' "$APP/Contents/Info.plist")
BUNDLE_ID=$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$APP/Contents/Info.plist")
echo "== product: Swoop $VERSION ($BUILD) $BUNDLE_ID =="
echo "   archs: $(lipo -archs "$APP/Contents/MacOS/Swoop")"
codesign --verify --deep --strict "$APP" && echo "   codesign: ok (ad-hoc)"

# Hard checks on what ships (2026-09-25): the app bundle must contain no local paths,
# and the sandbox entitlement must be present.
if LC_ALL=C grep -r -a -l "/Users/" "$APP" >/dev/null 2>&1; then
  echo "FAIL: the app bundle contains local paths (/Users/...):"
  LC_ALL=C grep -r -a -l "/Users/" "$APP"
  exit 1
fi
echo "   local paths: none"
codesign -d --entitlements - "$APP" 2>/dev/null | grep -q "com.apple.security.app-sandbox" \
  || { echo "FAIL: sandbox entitlement missing — the app would open a different container"; exit 1; }
echo "   sandbox entitlement: present"

mkdir -p "$DIST"
rm -rf "$DIST"/Swoop-*.dmg "$DIST"/Swoop-*.zip "$DIST"/SHA256SUMS.txt
STAGE="$(mktemp -d)"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"

DMG="$DIST/Swoop-$VERSION.dmg"
ZIP="$DIST/Swoop-$VERSION.zip"
echo "== dmg =="
hdiutil create -volname "Swoop $VERSION" -srcfolder "$STAGE" -ov -format UDZO -fs HFS+ "$DMG" >/dev/null
echo "== zip =="
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"
rm -rf "$STAGE"

# Keep the dSYM for this build: a stripped binary's crash reports can only be symbolicated
# with it, and the build folder is overwritten next time. Kept apart from the release assets
# (dist/symbols/, never uploaded — it is full of local paths by nature).
DSYM="$DERIVED/Build/Products/Release/Swoop.app.dSYM"
if [ -d "$DSYM" ]; then
  mkdir -p "$DIST/symbols"
  ditto -c -k --keepParent "$DSYM" "$DIST/symbols/Swoop-$VERSION-$BUILD.dSYM.zip"
  echo "== dSYM kept: dist/symbols/Swoop-$VERSION-$BUILD.dSYM.zip =="
else
  echo "WARN: no dSYM at $DSYM"
fi

echo "== sha256 =="
(cd "$DIST" && shasum -a 256 "$(basename "$DMG")" "$(basename "$ZIP")" | tee SHA256SUMS.txt)
ls -la "$DIST"
