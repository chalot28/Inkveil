#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "[!] iOS build requires running on macOS with Xcode installed." >&2
  exit 1
fi

OUT_DIR="dist/ios"
mkdir -p "$OUT_DIR"

IOS_SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
SIM_SDK="$(xcrun --sdk iphonesimulator --show-sdk-path)"
IOS_CC="$(xcrun --sdk iphoneos --find clang)"
SIM_CC="$(xcrun --sdk iphonesimulator --find clang)"

echo "[*] Building iOS device (arm64)..."
CGO_ENABLED=1 GOOS=ios GOARCH=arm64 \
  CC="$IOS_CC -isysroot $IOS_SDK -miphoneos-version-min=13.0" \
  go build -buildmode=c-archive -ldflags="-s -w" -o "$OUT_DIR/libinkveil_collab_ios.a" .

echo "[*] Building iOS simulator (arm64)..."
CGO_ENABLED=1 GOOS=ios GOARCH=arm64 \
  CC="$SIM_CC -isysroot $SIM_SDK -mios-simulator-version-min=13.0 -target arm64-apple-ios13.0-simulator" \
  go build -buildmode=c-archive -ldflags="-s -w" -o "$OUT_DIR/libinkveil_collab_sim_arm64.a" .

echo "[*] Building iOS simulator (amd64)..."
CGO_ENABLED=1 GOOS=ios GOARCH=amd64 \
  CC="$SIM_CC -isysroot $SIM_SDK -mios-simulator-version-min=13.0 -target x86_64-apple-ios13.0-simulator" \
  go build -buildmode=c-archive -ldflags="-s -w" -o "$OUT_DIR/libinkveil_collab_sim_amd64.a" .

lipo -create \
  "$OUT_DIR/libinkveil_collab_sim_arm64.a" \
  "$OUT_DIR/libinkveil_collab_sim_amd64.a" \
  -output "$OUT_DIR/libinkveil_collab_sim.a"

rm -rf "$OUT_DIR/libinkveil_collab.xcframework"
xcodebuild -create-xcframework \
  -library "$OUT_DIR/libinkveil_collab_ios.a" -headers "$OUT_DIR" \
  -library "$OUT_DIR/libinkveil_collab_sim.a" -headers "$OUT_DIR" \
  -output "$OUT_DIR/libinkveil_collab.xcframework"

rm -f "$OUT_DIR"/libinkveil_collab_*.a
echo "[+] Built: $OUT_DIR/libinkveil_collab.xcframework"
