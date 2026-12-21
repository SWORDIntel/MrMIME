#!/usr/bin/env bash
set -Eeuo pipefail

# MrMIME — Snapshot current live system/user MIME & desktop configs back into payload/
# Logs to both console and ./logs/mrmime-snapshot-<ts>.log

SCRIPT_PATH="$(readlink -f "${BASH_SOURCE[0]}")"
SCRIPT_DIR="$(cd -- "$(dirname -- "$SCRIPT_PATH")" && pwd -P)"
PAYLOAD_DIR="${SCRIPT_DIR}/payload"

# shellcheck source=bin/logging.sh
source "${SCRIPT_DIR}/bin/logging.sh"
TIMESTAMP="$(date -u +%Y%m%d-%H%M%S)"
LOG_FILE="${SCRIPT_DIR}/logs/mrmime-snapshot-${TIMESTAMP}.log"
mrmime_log_init "$LOG_FILE" "latest-snapshot.log"
trap mrmime_log_finish EXIT

printf '[%s] MrMIME Snapshot (log: %s)\n' "$(date -u +%H:%M:%S)" "$LOG_FILE"
mkdir -p "${PAYLOAD_DIR}/config" "${PAYLOAD_DIR}/mime" "${PAYLOAD_DIR}/applications"

copy_if_exists() {
  local src="$1" dst="$2"
  if [[ -f "$src" ]]; then
    cp -a "$src" "$dst"
    echo "[OK]   $src -> $dst"
  else
    echo "[SKIP] Missing: $src"
  fi
}

copy_if_exists "${HOME}/.config/mimeapps.list" "${PAYLOAD_DIR}/config/mimeapps.list"
copy_if_exists "${HOME}/.config/QtProject/qtlogging.ini" "${PAYLOAD_DIR}/config/qtlogging.ini"
copy_if_exists "${HOME}/.local/share/mime/packages/dev-text-types.xml" "${PAYLOAD_DIR}/mime/dev-text-types.xml"
copy_if_exists "${HOME}/.local/share/mime/packages/sec-re-types.xml" "${PAYLOAD_DIR}/mime/sec-re-types.xml"
copy_if_exists "${HOME}/.local/share/mime/packages/peazip-pea.xml" "${PAYLOAD_DIR}/mime/peazip-pea.xml"
copy_if_exists "/usr/local/share/mime/packages/renderdoc-capture.xml" "${PAYLOAD_DIR}/mime/renderdoc-capture.xml"
copy_if_exists "${HOME}/.local/share/applications/sublime_text.desktop" "${PAYLOAD_DIR}/applications/sublime_text.desktop"
copy_if_exists "${HOME}/.local/share/applications/xfreerdp3-file.desktop" "${PAYLOAD_DIR}/applications/xfreerdp3-file.desktop"

echo "Snapshot complete."
