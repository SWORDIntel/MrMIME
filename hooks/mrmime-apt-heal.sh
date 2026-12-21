#!/usr/bin/env bash
# MrMIME Post-APT Auto-Healer (/usr/local/libexec/mrmime-apt-heal)
# Logs all healing actions to both console and /var/log/mrmime-apt-heal.log.
set -euo pipefail

LOG_FILE="/var/log/mrmime-apt-heal.log"
log_both() {
  local msg="[$(date -u +%Y-%m-%dT%H:%M:%SZ)] [mrmime-apt-heal] $*"
  echo "$msg"
  echo "$msg" >> "$LOG_FILE" 2>/dev/null || true
}

SYS_FREERDP="/usr/share/applications/xfreerdp3-file.desktop"
CHANGED=0

if [[ -f "$SYS_FREERDP" ]] && grep -q '^Actions=Edit;' "$SYS_FREERDP" && ! grep -q '^\[Desktop Action Edit\]' "$SYS_FREERDP"; then
  sed -i '/^Actions=Edit;/d' "$SYS_FREERDP"
  log_both "Removed undefined Actions=Edit; from $SYS_FREERDP"
  CHANGED=1
fi
if [[ -f "${SYS_FREERDP}.bak" ]]; then
  rm -f "${SYS_FREERDP}.bak"
  log_both "Removed stray ${SYS_FREERDP}.bak"
  CHANGED=1
fi

if [[ -d /usr/local/share/mime/packages ]] && compgen -G "/usr/local/share/mime/packages/*.xml" >/dev/null 2>&1; then
  if [[ ! -f /usr/local/share/mime/mime.cache ]] || [[ /usr/local/share/mime/packages -nt /usr/local/share/mime/mime.cache ]]; then
    if update-mime-database /usr/local/share/mime >> "$LOG_FILE" 2>&1; then
      log_both "Recompiled /usr/local/share/mime"
    else
      log_both "WARN: update-mime-database /usr/local/share/mime failed"
    fi
  fi
fi

if [[ -f /etc/xdg/menus/plasma-applications.menu && ! -e /etc/xdg/menus/applications.menu ]]; then
  ln -sfn plasma-applications.menu /etc/xdg/menus/applications.menu
  log_both "Restored symlink /etc/xdg/menus/applications.menu -> plasma-applications.menu"
  CHANGED=1
fi

if [[ -f /usr/share/applications/signal.desktop && -f /usr/share/applications/signal-desktop.desktop ]]; then
  if ! dpkg -S /usr/share/applications/signal.desktop >/dev/null 2>&1; then
    rm -f /usr/share/applications/signal.desktop
    log_both "Removed unpackaged duplicate /usr/share/applications/signal.desktop"
    CHANGED=1
  fi
fi

if [[ "$CHANGED" -eq 1 ]]; then
  update-desktop-database /usr/share/applications >> "$LOG_FILE" 2>&1 || true
  log_both "Updated /usr/share/applications desktop database"
fi
exit 0
