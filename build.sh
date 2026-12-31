#!/bin/bash
# 사용법: build.sh iphoneos | iphonesimulator
set -euo pipefail
cd "$(dirname "$0")"
SDK=$1; TARGET=arm64-apple-ios16.4; [ "$SDK" = iphonesimulator ] && TARGET=$TARGET-simulator
OUT=build/$SDK; APP=$OUT/Payload/FrameAnim.app
rm -rf "$OUT"; mkdir -p "$APP/www"
xcrun -sdk "$SDK" swiftc -O -swift-version 5 -parse-as-library -module-name FrameAnim -target "$TARGET" App.swift -o "$APP/FrameAnim"
cp www/* "$APP/www/"; cp icons/*.png "$APP/"; cp Info.plist "$APP/Info.plist"
V=$(xcrun -sdk "$SDK" --show-sdk-version)
for kv in "DTPlatformName $SDK" "DTPlatformVersion $V" "DTSDKName $SDK$V"; do set -- $kv; plutil -insert "$1" -string "$2" "$APP/Info.plist"; done
[ "$SDK" = iphonesimulator ] && plutil -replace CFBundleSupportedPlatforms -json '["iPhoneSimulator"]' "$APP/Info.plist"
plutil -lint "$APP/Info.plist"; plutil -convert binary1 "$APP/Info.plist"; printf 'APPL????' > "$APP/PkgInfo"
if [ "$SDK" = iphoneos ]; then
  xcrun strip -x "$APP/FrameAnim"; codesign --remove-signature "$APP/FrameAnim" || true
  (cd "$OUT" && zip -qry ../FrameAnim-unsigned.ipa Payload)
else codesign -s - --force "$APP"; fi
