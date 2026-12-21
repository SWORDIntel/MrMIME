#!/usr/bin/env bash
# Shared dual console + file logging helper for MrMIME scripts.
# Uses a FIFO + explicit tee PID so every byte flushes deterministically to BOTH
# console and log file before the script exits (no dropped tail lines).

_MRMIME_LOG_FIFO=""
_MRMIME_TEE_PID=""
_MRMIME_LOG_FILE=""
_MRMIME_LOG_OWNER=""
_MRMIME_LOG_DIR=""
_MRMIME_LATEST_LINK=""

mrmime_log_init() {
  local log_file="$1"
  local latest_link="${2:-}"
  local owner="${3:-}"

  _MRMIME_LOG_FILE="$log_file"
  _MRMIME_LATEST_LINK="$latest_link"
  _MRMIME_LOG_OWNER="$owner"
  _MRMIME_LOG_DIR="$(dirname "$log_file")"

  mkdir -p "$_MRMIME_LOG_DIR"
  : > "$_MRMIME_LOG_FILE"

  if [[ -n "$_MRMIME_LATEST_LINK" ]]; then
    ln -sfn "$(basename "$_MRMIME_LOG_FILE")" "${_MRMIME_LOG_DIR}/${_MRMIME_LATEST_LINK}"
  fi

  _MRMIME_LOG_FIFO="$(mktemp -u "/tmp/mrmime-log-XXXXXX.fifo")"
  mkfifo -m 0600 "$_MRMIME_LOG_FIFO"

  # Save original stdout/stderr on FD 3/4 so we can restore & flush cleanly on exit
  exec 3>&1 4>&2
  if command -v stdbuf >/dev/null 2>&1; then
    stdbuf -oL tee -a "$_MRMIME_LOG_FILE" < "$_MRMIME_LOG_FIFO" >&3 &
  else
    tee -a "$_MRMIME_LOG_FILE" < "$_MRMIME_LOG_FIFO" >&3 &
  fi
  _MRMIME_TEE_PID=$!

  exec 1>"$_MRMIME_LOG_FIFO" 2>&1
}

mrmime_log_finish() {
  local rc=$?
  # Close redirected stdout/stderr so tee sees EOF and flushes completely
  if [[ -n "${_MRMIME_TEE_PID:-}" ]]; then
    exec 1>&3 2>&4 3>&- 4>&- 2>/dev/null || true
    wait "$_MRMIME_TEE_PID" 2>/dev/null || true
    _MRMIME_TEE_PID=""
  fi
  if [[ -n "${_MRMIME_LOG_FIFO:-}" ]]; then
    rm -f "$_MRMIME_LOG_FIFO"
    _MRMIME_LOG_FIFO=""
  fi
  if [[ -n "${_MRMIME_LOG_OWNER:-}" ]]; then
    chown "$_MRMIME_LOG_OWNER" "$_MRMIME_LOG_FILE" 2>/dev/null || true
    chown "$_MRMIME_LOG_OWNER" "$_MRMIME_LOG_DIR" 2>/dev/null || true
    if [[ -n "${_MRMIME_LATEST_LINK:-}" && -L "${_MRMIME_LOG_DIR}/${_MRMIME_LATEST_LINK}" ]]; then
      chown -h "$_MRMIME_LOG_OWNER" "${_MRMIME_LOG_DIR}/${_MRMIME_LATEST_LINK}" 2>/dev/null || true
    fi
  fi
  return "$rc"
}
