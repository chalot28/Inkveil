#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
OUT_DIR="$SCRIPT_DIR/dist/linux"
mkdir -p "$OUT_DIR"

cd "$SCRIPT_DIR"
CGO_ENABLED=1 go build -buildmode=c-shared -o "$OUT_DIR/libinkveil_collab.so" .
echo "Built $OUT_DIR/libinkveil_collab.so"
