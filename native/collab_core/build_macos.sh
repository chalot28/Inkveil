#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "[!] macOS build requires running on macOS with Xcode Command Line Tools." >&2
  exit 1
fi

OUT_DIR="dist/macos"
mkdir -p "$OUT_DIR"

echo "[*] Building macOS arm64 & amd64..."
CGO_ENABLED=1 GOOS=darwin GOARCH=arm64 \
  go build -buildmode=c-shared -ldflags="-s -w" -o "$OUT_DIR/libinkveil_collab_arm64.dylib" .
CGO_ENABLED=1 GOOS=darwin GOARCH=amd64 \
  go build -buildmode=c-shared -ldflags="-s -w" -o "$OUT_DIR/libinkveil_collab_amd64.dylib" .

lipo -create \
  "$OUT_DIR/libinkveil_collab_arm64.dylib" \
  "$OUT_DIR/libinkveil_collab_amd64.dylib" \
  -output "$OUT_DIR/libinkveil_collab.dylib"
rm -f "$OUT_DIR/libinkveil_collab_arm64.dylib" "$OUT_DIR/libinkveil_collab_amd64.dylib"
echo "[+] Built universal binary: $OUT_DIR/libinkveil_collab.dylib"
