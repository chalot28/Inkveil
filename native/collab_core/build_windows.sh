#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"

OUT_DIR="dist/windows"
mkdir -p "$OUT_DIR"

CC_BIN=""
if command -v x86_64-w64-mingw32-gcc >/dev/null 2>&1; then
  CC_BIN="x86_64-w64-mingw32-gcc"
elif [[ "$(uname -s)" == MINGW* || "$(uname -s)" == MSYS* || "$(uname -s)" == CYGWIN* ]] && command -v gcc >/dev/null 2>&1; then
  CC_BIN="gcc"
else
  echo "[!] MinGW-w64 not found (install gcc-mingw-w64-x86-64 on Linux, or run on Windows with MinGW)." >&2
  exit 1
fi

echo "[*] Building Windows amd64 with $CC_BIN..."
CGO_ENABLED=1 GOOS=windows GOARCH=amd64 CC="$CC_BIN" \
  go build -buildmode=c-shared -ldflags="-s -w" -o "$OUT_DIR/inkveil_collab.dll" .
echo "[+] Built: $OUT_DIR/inkveil_collab.dll"
