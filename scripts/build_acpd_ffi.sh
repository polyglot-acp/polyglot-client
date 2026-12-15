#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CLIENT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
CODE_ROOT="$(cd "${CLIENT_ROOT}/.." && pwd)"

ACPD_REPO="${1:-}"
if [[ -z "${ACPD_REPO}" ]]; then
  for candidate in polyglot-acpd-impl polyglot-acpd; do
    if [[ -f "${CODE_ROOT}/${candidate}/Cargo.toml" ]]; then
      ACPD_REPO="${CODE_ROOT}/${candidate}"
      break
    fi
  done
fi

if [[ -z "${ACPD_REPO}" || ! -f "${ACPD_REPO}/Cargo.toml" ]]; then
  echo "Could not locate polyglot-acpd workspace. Usage: $0 [path-to-polyglot-acpd]" >&2
  exit 1
fi

(cd "${ACPD_REPO}" && cargo build --release -p acpd-ffi)

case "$(uname -s)" in
  Darwin)
    SRC="${ACPD_REPO}/target/release/libacpd_ffi.dylib"
    DST_DIR="${CLIENT_ROOT}/app/macos/acpd"
    ;;
  Linux)
    SRC="${ACPD_REPO}/target/release/libacpd_ffi.so"
    DST_DIR="${CLIENT_ROOT}/app/linux/acpd"
    ;;
  *)
    echo "Unsupported host OS for shell helper: $(uname -s)" >&2
    exit 1
    ;;
esac

mkdir -p "${DST_DIR}"
cp -f "${SRC}" "${DST_DIR}/"
if [[ "$(uname -s)" == "Darwin" ]]; then
  install_name_tool -id "@rpath/libacpd_ffi.dylib" "${DST_DIR}/libacpd_ffi.dylib"
fi
echo "Staged ${DST_DIR}/$(basename "${SRC}")"
