#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"
mkdir -p dist/linux

echo "[*] Building libinkveil_vpn.so for Linux (amd64)..."
CGO_ENABLED=1 go build -buildmode=c-shared -ldflags="-s -w" -o dist/linux/libinkveil_vpn.so .
echo "[+] Built: $(pwd)/dist/linux/libinkveil_vpn.so"
