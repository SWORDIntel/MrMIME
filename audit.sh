#!/usr/bin/env bash
set -Eeuo pipefail

# MrMIME Module 1 — Read-Only Drift & Health Auditor
# Logs to both console and ./logs/mrmime-audit-<ts>.log (unless --json or --no-log is passed).

SCRIPT_PATH="$(readlink -f "${BASH_SOURCE[0]}")"
SCRIPT_DIR="$(cd -- "$(dirname -- "$SCRIPT_PATH")" && pwd -P)"

LOG_FILE=""
NO_LOG=0
JSON_MODE=0
PASS_ARGS=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --log)    LOG_FILE="${2:-}"; shift 2 ;;
    --no-log) NO_LOG=1; shift ;;
    --json)   JSON_MODE=1; PASS_ARGS+=("$1"); shift ;;
    *)        PASS_ARGS+=("$1"); shift ;;
  esac
done

if [[ "$JSON_MODE" -eq 1 || "$NO_LOG" -eq 1 ]]; then
  if [[ -n "$LOG_FILE" ]]; then
    mkdir -p "$(dirname "$LOG_FILE")"
    python3 "${SCRIPT_DIR}/bin/mrmime_cli.py" audit "${PASS_ARGS[@]}" 2>&1 | tee "$LOG_FILE"
    exit "${PIPESTATUS[0]}"
  fi
  exec python3 "${SCRIPT_DIR}/bin/mrmime_cli.py" audit "${PASS_ARGS[@]}"
fi

# Default: log to both console and ./logs/mrmime-audit-<ts>.log
# shellcheck source=bin/logging.sh
source "${SCRIPT_DIR}/bin/logging.sh"
TIMESTAMP="$(date -u +%Y%m%d-%H%M%S)"
LOG_FILE="${LOG_FILE:-${SCRIPT_DIR}/logs/mrmime-audit-${TIMESTAMP}.log}"
mrmime_log_init "$LOG_FILE" "latest-audit.log"
trap mrmime_log_finish EXIT

printf '[%s] MrMIME Audit (log: %s)\n' "$(date -u +%H:%M:%S)" "$LOG_FILE"
python3 "${SCRIPT_DIR}/bin/mrmime_cli.py" audit "${PASS_ARGS[@]}"
