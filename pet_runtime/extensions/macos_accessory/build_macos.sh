#!/usr/bin/env bash
set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
OUT_DIR="$DIR/bin"
OUT_LIB="$OUT_DIR/libpet_macos_accessory.macos.universal.dylib"

mkdir -p "$OUT_DIR"

clang \
  -arch arm64 -arch x86_64 \
  -mmacosx-version-min=12.0 \
  -shared -fPIC -fobjc-arc -O2 -Wall -Wextra \
  -framework Cocoa \
  "$DIR/pet_macos_accessory.m" \
  -o "$OUT_LIB"

codesign --force --sign - "$OUT_LIB"
lipo -info "$OUT_LIB"
ls -lh "$OUT_LIB"
