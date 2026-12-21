#!/usr/bin/env bash
set -Eeuo pipefail

# MrMIME Installer — runs full sudo installation (dependencies, profiles, MIME XMLs,
# desktop overrides, CLI /usr/local/bin/mrmime, APT auto-heal hook, systemd daily timer,
# KF6 thumbnails, cache rebuild, and verification) with live output to BOTH console and log file.

SCRIPT_PATH="$(readlink -f "${BASH_SOURCE[0]}")"
SCRIPT_DIR="$(cd -- "$(dirname -- "$SCRIPT_PATH")" && pwd -P)"
LOG_DIR="${SCRIPT_DIR}/logs"
TIMESTAMP="$(date -u +%Y%m%d-%H%M%S)"

HAS_CUSTOM_LOG=0
for arg in "$@"; do
  if [[ "$arg" == "--log" ]]; then
    HAS_CUSTOM_LOG=1
    break
  fi
done

if [[ "$HAS_CUSTOM_LOG" -eq 1 ]]; then
  exec "${SCRIPT_DIR}/restore.sh" "$@"
else
  INSTALL_LOG="${LOG_DIR}/mrmime-install-${TIMESTAMP}.log"
  exec "${SCRIPT_DIR}/restore.sh" --log "$INSTALL_LOG" --latest-link "latest-install.log" "$@"
fi
