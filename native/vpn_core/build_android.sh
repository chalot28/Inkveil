#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"

ANDROID_SDK="${ANDROID_HOME:-$HOME/Android/Sdk}"
NDK_DIR="${ANDROID_NDK_HOME:-$(ls -d "$ANDROID_SDK"/ndk/* 2>/dev/null | sort -V | tail -n 1)}"
if [[ -z "${NDK_DIR:-}" || ! -d "$NDK_DIR" ]]; then
  echo "[!] Android NDK not found. Set ANDROID_NDK_HOME or ANDROID_HOME." >&2
  exit 1
fi

TOOLCHAIN="$NDK_DIR/toolchains/llvm/prebuilt/linux-x86_64/bin"
JNI_BASE="../../android/app/src/main/jniLibs"
API=24

build_abi() {
  local ABI="$1"
  local GOARCH="$2"
  local CC="$3"
  local GOARM="${4:-}"
  local OUT_DIR="$JNI_BASE/$ABI"
  mkdir -p "$OUT_DIR"

  echo "[*] Building $ABI ($GOARCH)..."
  env CGO_ENABLED=1 GOOS=android GOARCH="$GOARCH" ${GOARM:+GOARM="$GOARM"} \
    CC="$TOOLCHAIN/$CC" \
    go build -buildmode=c-shared -ldflags="-s -w" -o "$OUT_DIR/libinkveil_vpn.so" .
  echo "[+] Built: $OUT_DIR/libinkveil_vpn.so"
}

build_abi "arm64-v8a" "arm64" "aarch64-linux-android${API}-clang"
build_abi "armeabi-v7a" "arm" "armv7a-linux-androideabi${API}-clang" "7"
