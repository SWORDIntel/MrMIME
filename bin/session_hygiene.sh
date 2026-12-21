#!/usr/bin/env bash
set -Eeuo pipefail

# MrMIME Module 5 — Live KDE Session, Portal & Thumbnailer Hygiene
# Safely reloads background KDE daemons without closing interactive Dolphin windows,
# configures Dolphin/KF6 thumbnailer plugins, and diagnoses/repairs split D-Bus ~/.xsession.

ACTION="${1:---status}"
shift || true

INCLUDE_DOLPHIN_DAEMON=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --include-dolphin-daemon) INCLUDE_DOLPHIN_DAEMON=1; shift ;;
    -h|--help)
      cat <<'EOF'
Usage: session_hygiene.sh [--status | --reload-daemons | --configure-thumbnails | --fix-xsession]

  --status                Show stale mime.cache/ksycoca FDs, duplicate daemons, .xsession & thumbnailer state
  --reload-daemons        Safely restart background kded6/xdg-desktop-portal-kde/kactivitymanagerd
                          (preserves open interactive Dolphin windows; pass --include-dolphin-daemon to also reload dolphin --daemon)
  --configure-thumbnails  Enable full KF6 thumbnailer plugin set in ~/.config/kdeglobals (50 MB preview cap)
  --fix-xsession          Replace 'exec dbus-run-session startplasma-x11' in ~/.xsession with 'exec startplasma-x11' (with backup)
EOF
      exit 0
      ;;
    *) echo "Unknown option: $1" >&2; exit 2 ;;
  esac
done

count_stale_fds() {
  python3 - <<'PYEOF'
import os
from pathlib import Path
uid = os.getuid()
targets = ("dolphin", "kded6", "xdg-desktop-por", "kactivitymanage", "plasmashell")
found = []
for p in Path("/proc").iterdir():
    if not p.name.isdigit(): continue
    try:
        if p.stat().st_uid != uid: continue
        comm = (p / "comm").read_text(errors="ignore").strip()
        if comm not in targets: continue
        stale = set()
        for fd in (p / "fd").iterdir():
            try:
                t = os.readlink(fd)
                if "(deleted)" in t and ("mime.cache" in t or "ksycoca" in t):
                    stale.add(Path(t.replace(" (deleted)", "")).name)
            except OSError:
                pass
        if stale:
            found.append(f"  {comm}[{p.name}]: {', '.join(sorted(stale))}")
    except OSError:
        pass
if not found:
    print("  None (all KDE processes map current mime.cache & ksycoca)")
else:
    print("\n".join(found))
PYEOF
}

case "$ACTION" in
  --status)
    echo "=== Stale mime.cache / ksycoca FDs ==="
    count_stale_fds
    echo ""
    echo "=== Duplicate KDE/Portal Daemons ==="
    for proc in kded6 xdg-desktop-portal xdg-desktop-portal-kde kactivitymanagerd; do
      pids="$(pgrep -u "$USER" -f "(^|/)${proc}(\$| )" 2>/dev/null | tr '\n' ' ' || true)"
      cnt="$(wc -w <<< "${pids}")"
      printf "  %-24s count=%-2d pids=%s\n" "$proc" "$cnt" "${pids:-none}"
    done
    echo ""
    echo "=== ~/.xsession D-Bus Check ==="
    if [[ -f "${HOME}/.xsession" ]]; then
      if grep -q 'dbus-run-session' "${HOME}/.xsession"; then
        echo "  [WARN] ~/.xsession uses dbus-run-session (splits Plasma bus from systemd --user):"
        sed 's/^/         /' "${HOME}/.xsession"
      else
        echo "  [OK]   ~/.xsession does not wrap Plasma in dbus-run-session"
      fi
    else
      echo "  [OK]   ~/.xsession not present (using display manager session directly)"
    fi
    echo ""
    echo "=== KF6 Thumbnailer Config (~/.config/kdeglobals [PreviewSettings]) ==="
    if command -v kreadconfig6 >/dev/null 2>&1; then
      echo "  Plugins     : $(kreadconfig6 --file kdeglobals --group PreviewSettings --key Plugins || echo '<default>')"
      echo "  MaximumSize : $(kreadconfig6 --file kdeglobals --group PreviewSettings --key MaximumSize || echo '<default>')"
    else
      echo "  kreadconfig6 not installed"
    fi
    ;;

  --reload-daemons)
    echo "=== Reloading Background KDE/Portal Daemons (preserving open Dolphin windows) ==="
    if command -v kbuildsycoca6 >/dev/null 2>&1; then
      kbuildsycoca6 --noincremental || true
    fi

    # Restart background kded6 via systemd if managed, otherwise gently restart only if safe
    if systemctl --user is-active --quiet plasma-kded6.service 2>/dev/null; then
      systemctl --user restart plasma-kded6.service && echo "[OK] Restarted plasma-kded6.service"
    else
      echo "[INFO] kded6 is running outside systemd --user; restarting kded6..."
      if command -v kded6 >/dev/null 2>&1; then
        pkill -u "$USER" -x kded6 2>/dev/null || true
        sleep 0.5
        nohup kded6 >/dev/null 2>&1 &
        disown || true
        echo "[OK] Respawned kded6"
      fi
    fi

    # Restart xdg-desktop-portal-kde (D-Bus auto-activates on next file dialog)
    if systemctl --user is-active --quiet plasma-xdg-desktop-portal-kde.service 2>/dev/null; then
      systemctl --user restart plasma-xdg-desktop-portal-kde.service && echo "[OK] Restarted plasma-xdg-desktop-portal-kde.service"
    elif pgrep -u "$USER" -f '(^|/)xdg-desktop-portal-kde($| )' >/dev/null 2>&1; then
      pkill -u "$USER" -f '(^|/)xdg-desktop-portal-kde($| )' 2>/dev/null || true
      echo "[OK] Stopped stale xdg-desktop-portal-kde (will D-Bus activate with fresh mime.cache)"
    fi

    # Optionally restart background dolphin --daemon (never kills interactive Dolphin windows)
    if [[ "$INCLUDE_DOLPHIN_DAEMON" -eq 1 ]]; then
      if pgrep -u "$USER" -f '^/usr/bin/dolphin --daemon$' >/dev/null 2>&1; then
        pkill -u "$USER" -f '^/usr/bin/dolphin --daemon$' 2>/dev/null || true
        echo "[OK] Stopped background dolphin --daemon (interactive Dolphin windows untouched)"
      fi
    fi

    echo ""
    echo "=== Remaining Stale FDs ==="
    count_stale_fds
    ;;

  --configure-thumbnails)
    echo "=== Configuring KF6/Dolphin Thumbnailer Plugins ==="
    if ! command -v kwriteconfig6 >/dev/null 2>&1; then
      echo "[WARN] kwriteconfig6 not found; skipping thumbnailer config" >&2
      exit 0
    fi

    DESIRED_PLUGINS=(
      imagethumbnail
      jpegthumbnail
      svgthumbnail
      rawthumbnail
      exrthumbnail
      ffmpegthumbs
      ebookthumbnail
      djvuthumbnail
      comicbookthumbnail
      mobithumbnail
      opendocumentthumbnail
      fontthumbnail
      audiothumbnail
      appimagethumbnail
      blenderthumbnail
      directorythumbnail
      textthumbnail
      windowsimagethumbnail
    )

    AVAILABLE=()
    PLUGIN_DIR="/usr/lib/x86_64-linux-gnu/qt6/plugins/kf6/thumbcreator"
    for p in "${DESIRED_PLUGINS[@]}"; do
      if [[ -f "${PLUGIN_DIR}/${p}.so" ]]; then
        AVAILABLE+=("$p")
      fi
    done

    CSV="$(IFS=,; echo "${AVAILABLE[*]}")"
    kwriteconfig6 --file kdeglobals --group PreviewSettings --key Plugins "$CSV"
    kwriteconfig6 --file kdeglobals --group PreviewSettings --key MaximumSize 52428800
    kwriteconfig6 --file kdeglobals --group PreviewSettings --key MaximumRemoteSize 10485760
    echo "[OK] Enabled ${#AVAILABLE[@]} KF6 thumbnailer plugins in ~/.config/kdeglobals [PreviewSettings]:"
    echo "     ${CSV}"
    echo "[OK] Set MaximumSize=50MB, MaximumRemoteSize=10MB"
    ;;

  --fix-xsession)
    XS="${HOME}/.xsession"
    if [[ ! -f "$XS" ]]; then
      echo "[OK] ~/.xsession does not exist; nothing to fix."
      exit 0
    fi
    if ! grep -q 'dbus-run-session' "$XS"; then
      echo "[OK] ~/.xsession already clean (no dbus-run-session)."
      exit 0
    fi
    BAK="${XS}.bak.$(date -u +%Y%m%d-%H%M%S)"
    cp -a "$XS" "$BAK"
    sed -i 's/exec dbus-run-session startplasma-x11/exec startplasma-x11/g' "$XS"
    echo "[OK] Backed up $XS -> $BAK"
    echo "[OK] Updated $XS to share systemd --user D-Bus on next login:"
    sed 's/^/     /' "$XS"
    ;;

  *)
    echo "Unknown action: $ACTION" >&2
    exit 2
    ;;
esac
