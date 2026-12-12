#!/usr/bin/env bash
# Embed staged Rust polyglot-acpd FFI shared library into the macOS app bundle
# when present at app/macos/acpd/libacpd_ffi.dylib. No-op when absent so CI and
# pure-Dart fallback builds succeed without Rust artifacts.
set -euo pipefail

SRC="${SRCROOT}/acpd/libacpd_ffi.dylib"
if [[ ! -f "${SRC}" ]]; then
  exit 0
fi

DEST_DIR="${BUILT_PRODUCTS_DIR}/${FRAMEWORKS_FOLDER_PATH}"
mkdir -p "${DEST_DIR}"
DEST="${DEST_DIR}/libacpd_ffi.dylib"
cp -f "${SRC}" "${DEST}"

if command -v install_name_tool >/dev/null 2>&1; then
  install_name_tool -id "@rpath/libacpd_ffi.dylib" "${DEST}" || true
fi

if [[ -n "${EXPANDED_CODE_SIGN_IDENTITY:-}" && "${EXPANDED_CODE_SIGN_IDENTITY}" != "-" ]]; then
  codesign --force --sign "${EXPANDED_CODE_SIGN_IDENTITY}" --timestamp=none "${DEST}"
else
  codesign --force --sign - "${DEST}" || true
fi
