#!/usr/bin/env bash
set -euo pipefail

PLATFORM=""
ALLOW_UNRELEASED="false"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --platform)
      PLATFORM="${2:-}"
      shift 2
      ;;
    --allow-unreleased)
      ALLOW_UNRELEASED="true"
      shift
      ;;
    *)
      echo "Unknown argument: $1" >&2
      exit 2
      ;;
  esac
done

if [[ -z "${PLATFORM}" ]]; then
  case "$(uname -s)" in
    Darwin) PLATFORM="macos-universal" ;;
    Linux)  PLATFORM="linux-x64" ;;
    MINGW*|MSYS*|CYGWIN*) PLATFORM="windows-x64" ;;
    *)
      echo "Unsupported OS: $(uname -s)" >&2
      exit 1
      ;;
  esac
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CLIENT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
LOCK_PATH="${CLIENT_ROOT}/acpd-ffi.lock.json"

if [[ ! -f "${LOCK_PATH}" ]]; then
  echo "Missing lockfile: ${LOCK_PATH}" >&2
  exit 1
fi

PY="$(command -v python3 || command -v python)"
META="$("${PY}" - "${LOCK_PATH}" "${PLATFORM}" <<'PY'
import json
import sys

lock_path, platform = sys.argv[1], sys.argv[2]
data = json.load(open(lock_path, encoding="utf-8"))
repo = data.get("repo", "").strip()
version = data.get("version", "").strip()
asset = data.get("assets", {}).get(platform)
if asset is None:
    print(f"ERR:Platform '{platform}' not found in {lock_path}", file=sys.stderr)
    sys.exit(1)
print(repo)
print(version)
print(asset.get("filename", "").strip())
print(asset.get("stagePath", "").strip())
print(asset.get("sha256", "").strip().lower())
PY
)"

REPO="$(printf '%s\n' "${META}" | sed -n '1p')"
VERSION="$(printf '%s\n' "${META}" | sed -n '2p')"
FILENAME="$(printf '%s\n' "${META}" | sed -n '3p')"
STAGE_REL="$(printf '%s\n' "${META}" | sed -n '4p')"
EXPECTED_SHA="$(printf '%s\n' "${META}" | sed -n '5p')"

if [[ -z "${VERSION}" || "${VERSION}" == "unreleased" ]]; then
  if [[ "${ALLOW_UNRELEASED}" == "true" ]]; then
    echo "acpd-ffi.lock.json is set to '${VERSION}'; skipping prebuilt download (--allow-unreleased)."
    exit 0
  fi
  echo "acpd-ffi.lock.json is not pinned to a published polyglot-acpd release (version='${VERSION}')." >&2
  echo "Publish polyglot-acpd first, replace acpd-ffi.lock.json from its release assets, or use scripts/build_acpd_ffi.sh for local dev." >&2
  exit 1
fi

if [[ -z "${EXPECTED_SHA}" ]]; then
  echo "Missing sha256 for '${PLATFORM}' in ${LOCK_PATH} (version='${VERSION}')." >&2
  exit 1
fi

sha256_file() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print tolower($1)}'
  else
    shasum -a 256 "$1" | awk '{print tolower($1)}'
  fi
}

DST_PATH="${CLIENT_ROOT}/${STAGE_REL}"
mkdir -p "$(dirname "${DST_PATH}")"

if [[ -f "${DST_PATH}" ]]; then
  CURRENT_SHA="$(sha256_file "${DST_PATH}")"
  if [[ "${CURRENT_SHA}" == "${EXPECTED_SHA}" ]]; then
    echo "Verified cached ${STAGE_REL} (${VERSION}, sha256=${CURRENT_SHA})"
    exit 0
  fi
  echo "Cached ${STAGE_REL} checksum mismatch (${CURRENT_SHA} != ${EXPECTED_SHA}); re-downloading..."
fi

URL="https://github.com/${REPO}/releases/download/${VERSION}/${FILENAME}"
TMP_PATH="${DST_PATH}.download"

AUTH_ARGS=()
TOKEN="${GH_TOKEN:-${GITHUB_TOKEN:-}}"
if [[ -n "${TOKEN}" ]]; then
  AUTH_ARGS=(-H "Authorization: Bearer ${TOKEN}")
fi

echo "Downloading ${URL} ..."
curl -fsSL -H "User-Agent: polyglot-client-fetch-acpd-ffi" "${AUTH_ARGS[@]}" -o "${TMP_PATH}" "${URL}"

ACTUAL_SHA="$(sha256_file "${TMP_PATH}")"
if [[ "${ACTUAL_SHA}" != "${EXPECTED_SHA}" ]]; then
  rm -f "${TMP_PATH}"
  echo "SHA256 mismatch for ${FILENAME} (expected ${EXPECTED_SHA}, got ${ACTUAL_SHA})" >&2
  exit 1
fi

mv -f "${TMP_PATH}" "${DST_PATH}"
echo "Staged ${STAGE_REL} (${VERSION}, sha256=${ACTUAL_SHA})"
