#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"

chmod +x build_linux.sh build_android.sh build_windows.sh build_macos.sh build_ios.sh

HOST="$(uname -s)"
echo "[*] Host OS: $HOST"

if [[ "$HOST" == "Linux" ]]; then
  ./build_linux.sh
  if [[ -d "${ANDROID_HOME:-$HOME/Android/Sdk}/ndk" || -n "${ANDROID_NDK_HOME:-}" ]]; then
    ./build_android.sh
  else
    echo "[-] Skipped Android (NDK not found)."
  fi
  if command -v x86_64-w64-mingw32-gcc >/dev/null 2>&1; then
    ./build_windows.sh
  else
    echo "[-] Skipped Windows (install gcc-mingw-w64-x86-64 to cross-compile)."
  fi
  echo "[-] Skipped macOS/iOS (must be built on macOS with Xcode)."
elif [[ "$HOST" == "Darwin" ]]; then
  ./build_macos.sh
  ./build_ios.sh
  if [[ -d "${ANDROID_HOME:-$HOME/Android/Sdk}/ndk" || -n "${ANDROID_NDK_HOME:-}" ]]; then
    ./build_android.sh
  fi
else
  ./build_windows.sh
fi
