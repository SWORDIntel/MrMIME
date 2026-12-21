#!/usr/bin/env bash
set -Eeuo pipefail

# MrMIME v2 — Idempotent MIME, Desktop Handler, Profile, Hook & KDE Hygiene Restorer
# Runs as root (auto-elevates via sudo), logs simultaneously to console and log file.

SCRIPT_PATH="$(readlink -f "${BASH_SOURCE[0]}")"
SCRIPT_DIR="$(cd -- "$(dirname -- "$SCRIPT_PATH")" && pwd -P)"
PAYLOAD_DIR="${SCRIPT_DIR}/payload"
PROFILES_DIR="${SCRIPT_DIR}/profiles"
HOOKS_DIR="${SCRIPT_DIR}/hooks"
BIN_DIR="${SCRIPT_DIR}/bin"
LOG_DIR="${SCRIPT_DIR}/logs"

TARGET_USER=""
PROFILE="kde"
OVERLAYS=()
USE_STATIC=0
SKIP_DEPS=0
SKIP_VERIFY=0
NO_CLEANUP=0
NO_HOOKS=0
NO_THUMBNAILS=0
RELOAD_DAEMONS=0
FIX_XSESSION=0
CUSTOM_LOG=""
LATEST_LINK="latest.log"

usage() {
  cat <<'EOF'
Usage: sudo ./restore.sh [OPTIONS]

Options:
  --user <name>       Target desktop user (default: $SUDO_USER or repo owner)
  --profile <name>    Declarative profile: kde (default), cosmic, minimal (supports kde+sec-re)
  --overlay <name>    Apply profile overlay (repeatable, e.g. --overlay sec-re)
  --static            Restore static payload/config/mimeapps.list instead of profile synthesis
  --skip-deps         Skip apt-get dependency installation
  --skip-verify       Skip post-restore MIME/URI verification suite
  --no-cleanup        Skip removing stale userapp-*.desktop / legacy files
  --no-hooks          Skip installing apt auto-heal hook & systemd user audit timer
  --no-thumbnails     Skip configuring KF6/Dolphin thumbnailer plugins
  --reload-daemons    Restart background kded6/portal daemons after restore (keeps Dolphin windows)
  --fix-xsession      Repair split D-Bus 'dbus-run-session' in ~/.xsession (with backup)
  --log <path>        Write log to custom path (default: ./logs/mrmime-restore-<ts>.log)
  -h, --help          Show this help
EOF
}

ORIG_ARGS=("$@")
while [[ $# -gt 0 ]]; do
  case "$1" in
    --user)           TARGET_USER="${2:-}"; shift 2 ;;
    --profile)        PROFILE="${2:-kde}"; shift 2 ;;
    --overlay)        OVERLAYS+=("${2:-}"); shift 2 ;;
    --static)         USE_STATIC=1; shift ;;
    --skip-deps)      SKIP_DEPS=1; shift ;;
    --skip-verify)    SKIP_VERIFY=1; shift ;;
    --no-cleanup)     NO_CLEANUP=1; shift ;;
    --no-hooks)       NO_HOOKS=1; shift ;;
    --no-thumbnails)  NO_THUMBNAILS=1; shift ;;
    --reload-daemons) RELOAD_DAEMONS=1; shift ;;
    --fix-xsession)   FIX_XSESSION=1; shift ;;
    --log)            CUSTOM_LOG="${2:-}"; shift 2 ;;
    --latest-link)    LATEST_LINK="${2:-latest.log}"; shift 2 ;;
    -h|--help)        usage; exit 0 ;;
    *)                echo "Unknown argument: $1" >&2; usage; exit 2 ;;
  esac
done

# Auto-elevate via sudo if not root
if [[ ${EUID:-$(id -u)} -ne 0 ]]; then
  exec sudo --preserve-env=XDG_CURRENT_DESKTOP,XDG_DATA_DIRS,XDG_CONFIG_DIRS,XDG_MENU_PREFIX,KDE_SESSION_VERSION,KDE_FULL_SESSION,DISPLAY,WAYLAND_DISPLAY "$0" "${ORIG_ARGS[@]}"
fi

# Resolve target non-root user
if [[ -z "$TARGET_USER" ]]; then
  if [[ -n "${SUDO_USER:-}" && "${SUDO_USER}" != "root" ]]; then
    TARGET_USER="$SUDO_USER"
  else
    TARGET_USER="$(stat -c '%U' "$SCRIPT_DIR")"
  fi
fi

if ! id "$TARGET_USER" >/dev/null 2>&1; then
  echo "ERROR: Target user '$TARGET_USER' does not exist." >&2
  exit 1
fi

TARGET_GROUP="$(id -gn "$TARGET_USER")"
TARGET_HOME="$(getent passwd "$TARGET_USER" | cut -d: -f6)"
TARGET_UID="$(id -u "$TARGET_USER")"

if [[ -z "$TARGET_HOME" || ! -d "$TARGET_HOME" ]]; then
  echo "ERROR: Home directory for '$TARGET_USER' not found: '$TARGET_HOME'" >&2
  exit 1
fi

# Setup deterministic dual console + file logging (flushes completely on exit)
# shellcheck source=bin/logging.sh
source "${BIN_DIR}/logging.sh"
TIMESTAMP="$(date -u +%Y%m%d-%H%M%S)"
LOG_FILE="${CUSTOM_LOG:-${LOG_DIR}/mrmime-restore-${TIMESTAMP}.log}"
mrmime_log_init "$LOG_FILE" "$LATEST_LINK" "${TARGET_USER}:${TARGET_GROUP}"
# Also keep a standard system symlink at /var/log/mrmime.log when running as root
ln -sfn "$LOG_FILE" /var/log/mrmime.log 2>/dev/null || true

on_exit() {
  local rc=$?
  if [[ "$LATEST_LINK" != "latest.log" && -d "$LOG_DIR" ]]; then
    ln -sfn "$(basename "$LOG_FILE")" "${LOG_DIR}/latest.log" 2>/dev/null || true
    chown -h "${TARGET_USER}:${TARGET_GROUP}" "${LOG_DIR}/latest.log" 2>/dev/null || true
  fi
  mrmime_log_finish
  return "$rc"
}
trap on_exit EXIT
trap 'echo "[ERROR] Failed at line $LINENO: $BASH_COMMAND (exit $?)" >&2' ERR

log()  { printf '[%s] [INFO]  %s\n' "$(date -u +%H:%M:%S)" "$*"; }
warn() { printf '[%s] [WARN]  %s\n' "$(date -u +%H:%M:%S)" "$*"; }
step() { printf '\n========================================================================\n[%s] %s\n========================================================================\n' "$(date -u +%H:%M:%S)" "$*"; }

run_as_user() {
  sudo -u "$TARGET_USER" env \
    HOME="$TARGET_HOME" \
    USER="$TARGET_USER" \
    LOGNAME="$TARGET_USER" \
    XDG_RUNTIME_DIR="/run/user/${TARGET_UID}" \
    XDG_CURRENT_DESKTOP="${XDG_CURRENT_DESKTOP:-KDE}" \
    XDG_MENU_PREFIX="${XDG_MENU_PREFIX:-plasma-}" \
    KDE_SESSION_VERSION="${KDE_SESSION_VERSION:-6}" \
    KDE_FULL_SESSION="${KDE_FULL_SESSION:-true}" \
    QT_QPA_PLATFORM="${QT_QPA_PLATFORM:-offscreen}" \
    XDG_DATA_DIRS="${XDG_DATA_DIRS:-${TARGET_HOME}/.local/share/flatpak/exports/share:/var/lib/flatpak/exports/share:/usr/local/share:/usr/share}" \
    "$@"
}

install_file() {
  local src="$1" dst="$2" owner="$3" mode="$4"
  if [[ ! -f "$src" ]]; then
    warn "Payload missing, skipping: $src"
    return 0
  fi
  mkdir -p "$(dirname "$dst")"
  if [[ -f "$dst" ]] && ! cmp -s "$src" "$dst"; then
    local bak="${dst}.bak.${TIMESTAMP}"
    cp -a "$dst" "$bak"
    log "Backed up existing $dst -> $bak"
  fi
  install -m "$mode" "$src" "$dst"
  chown "$owner" "$dst"
  log "Installed $dst"
}

step "MrMIME v2 Restore Starting"
log "Repo dir    : $SCRIPT_DIR"
log "Target user : $TARGET_USER ($TARGET_GROUP), home=$TARGET_HOME"
log "Profile     : $PROFILE (overlays: ${OVERLAYS[*]:-none}, static=$USE_STATIC)"
log "Log file    : $LOG_FILE"

# ------------------------------------------------------------------------------
# 1. Install Dependencies & Global CLI Symlink
# ------------------------------------------------------------------------------
if [[ "$SKIP_DEPS" -eq 0 ]]; then
  step "1/8 Installing Dependencies"
  export DEBIAN_FRONTEND=noninteractive

  APT_PACKAGES=(
    shared-mime-info
    desktop-file-utils
    xdg-utils
    libglib2.0-bin
    python3
    okular
    okular-extra-backends
    kchmviewer
    libreoffice-writer
    libreoffice-calc
    libreoffice-impress
    libreoffice-draw
    gwenview
    kimageformat6-plugins
    qt6-image-formats-plugins
    vlc
    f3d
    sqlitebrowser
    okteta
    wireshark
    transmission-qt
    remmina
    ark
    dolphin
    kio-extras
    ffmpegthumbs
    kdegraphics-thumbnailers
    plasma-discover
    libkf6config-bin
  )

  if ! command -v subl >/dev/null 2>&1 && ! dpkg -s sublime-text >/dev/null 2>&1; then
    log "Sublime Text not found; adding official Sublime Text apt repository..."
    apt-get update
    apt-get install -y apt-transport-https ca-certificates curl gnupg
    install -d -m 0755 /etc/apt/keyrings
    curl -fsSL https://download.sublimetext.com/sublimehq-pub.gpg | gpg --dearmor --yes -o /etc/apt/keyrings/sublimehq-pub.gpg
    echo "deb [signed-by=/etc/apt/keyrings/sublimehq-pub.gpg] https://download.sublimetext.com/ apt/stable/" > /etc/apt/sources.list.d/sublime-text.list
    APT_PACKAGES+=(sublime-text)
  else
    log "Sublime Text already installed: $(command -v subl || echo 'package sublime-text')"
  fi

  MISSING_PKGS=()
  UNAVAILABLE_PKGS=()
  log "Refreshing apt package lists..."
  apt-get update
  for pkg in "${APT_PACKAGES[@]}"; do
    if dpkg -s "$pkg" >/dev/null 2>&1; then
      continue
    fi
    if apt-cache show "$pkg" >/dev/null 2>&1; then
      MISSING_PKGS+=("$pkg")
    else
      UNAVAILABLE_PKGS+=("$pkg")
    fi
  done

  if [[ ${#MISSING_PKGS[@]} -gt 0 ]]; then
    log "Installing ${#MISSING_PKGS[@]} missing package(s): ${MISSING_PKGS[*]}"
    if printf '%s\n' "${MISSING_PKGS[@]}" | grep -qx 'wireshark'; then
      echo "wireshark-common wireshark-common/install-setuid boolean true" | debconf-set-selections 2>/dev/null || true
    fi
    apt-get install -y "${MISSING_PKGS[@]}"
  else
    log "All apt dependencies already installed."
  fi

  if [[ ${#UNAVAILABLE_PKGS[@]} -gt 0 ]]; then
    warn "Skipped unavailable apt packages on this distro: ${UNAVAILABLE_PKGS[*]}"
  fi
else
  step "1/8 Skipping Dependency Installation (--skip-deps)"
fi

# Install /usr/local/bin/mrmime CLI symlink
ln -sfn "${SCRIPT_DIR}/mrmime" /usr/local/bin/mrmime
log "Linked /usr/local/bin/mrmime -> ${SCRIPT_DIR}/mrmime"

# ------------------------------------------------------------------------------
# 2. Restore Custom MIME Packages (Dev + Sec/RE + PeaZip + RenderDoc)
# ------------------------------------------------------------------------------
step "2/8 Restoring Custom MIME Definitions"
mkdir -p "${TARGET_HOME}/.local/share/mime/packages" /usr/local/share/mime/packages
chown -R "${TARGET_USER}:${TARGET_GROUP}" "${TARGET_HOME}/.local/share/mime"

install_file "${PAYLOAD_DIR}/mime/dev-text-types.xml" \
  "${TARGET_HOME}/.local/share/mime/packages/dev-text-types.xml" \
  "${TARGET_USER}:${TARGET_GROUP}" 0644

install_file "${PAYLOAD_DIR}/mime/sec-re-types.xml" \
  "${TARGET_HOME}/.local/share/mime/packages/sec-re-types.xml" \
  "${TARGET_USER}:${TARGET_GROUP}" 0644

install_file "${PAYLOAD_DIR}/mime/peazip-pea.xml" \
  "${TARGET_HOME}/.local/share/mime/packages/peazip-pea.xml" \
  "${TARGET_USER}:${TARGET_GROUP}" 0644

install_file "${PAYLOAD_DIR}/mime/renderdoc-capture.xml" \
  "/usr/local/share/mime/packages/renderdoc-capture.xml" \
  "root:root" 0644

if [[ -f "${TARGET_HOME}/.local/share/mime/packages/renderdoc.xml" ]]; then
  rm -f "${TARGET_HOME}/.local/share/mime/packages/renderdoc.xml"
  log "Removed duplicate user ${TARGET_HOME}/.local/share/mime/packages/renderdoc.xml"
fi

# Compile MIME DBs now so profile generator sees every custom MIME type
update-mime-database /usr/local/share/mime
run_as_user update-mime-database "${TARGET_HOME}/.local/share/mime"
log "Compiled /usr/local/share/mime and ${TARGET_HOME}/.local/share/mime"

# ------------------------------------------------------------------------------
# 3. Restore Desktop Overrides, Patch Scheme Handlers & Cleanup
# ------------------------------------------------------------------------------
step "3/8 Restoring Desktop Overrides, URI Schemes & Cleanup"
mkdir -p "${TARGET_HOME}/.local/share/applications"
chown "${TARGET_USER}:${TARGET_GROUP}" "${TARGET_HOME}/.local/share/applications"

install_file "${PAYLOAD_DIR}/applications/xfreerdp3-file.desktop" \
  "${TARGET_HOME}/.local/share/applications/xfreerdp3-file.desktop" \
  "${TARGET_USER}:${TARGET_GROUP}" 0644

SYS_FREERDP="/usr/share/applications/xfreerdp3-file.desktop"
if [[ -f "$SYS_FREERDP" ]] && grep -q '^Actions=Edit;' "$SYS_FREERDP" && ! grep -q '^\[Desktop Action Edit\]' "$SYS_FREERDP"; then
  sed -i '/^Actions=Edit;/d' "$SYS_FREERDP"
  log "Removed undefined Actions=Edit; from $SYS_FREERDP"
fi
rm -f "${SYS_FREERDP}.bak"

ensure_desktop_mime() {
  local desktop_file="$1" mime="$2"
  [[ -f "$desktop_file" ]] || return 0
  if ! grep -q "^MimeType=.*${mime};" "$desktop_file"; then
    if grep -q '^MimeType=' "$desktop_file"; then
      sed -i "s|^MimeType=\(.*\)$|MimeType=\1${mime};|" "$desktop_file"
      sed -i 's|;;|;|g' "$desktop_file"
    else
      printf '\nMimeType=%s;\n' "$mime" >> "$desktop_file"
    fi
    chown "${TARGET_USER}:${TARGET_GROUP}" "$desktop_file"
    log "Added ${mime}; to ${desktop_file}"
  fi
}

ensure_desktop_mime "${TARGET_HOME}/.local/share/applications/tutanota-desktop.desktop" "x-scheme-handler/tuta"
ensure_desktop_mime "${TARGET_HOME}/.local/share/applications/betterbird.desktop" "x-scheme-handler/net.thunderbird"
for tg_desktop in "${TARGET_HOME}/.local/share/applications"/*telegram*.desktop "${TARGET_HOME}/.local/share/applications"/*64gram*.desktop; do
  [[ -f "$tg_desktop" ]] || continue
  ensure_desktop_mime "$tg_desktop" "x-scheme-handler/ton"
  ensure_desktop_mime "$tg_desktop" "x-scheme-handler/tonsite"
done

if [[ "$NO_CLEANUP" -eq 0 ]]; then
  shopt -s nullglob
  userapps=("${TARGET_HOME}/.local/share/applications"/userapp-*.desktop)
  shopt -u nullglob
  if [[ ${#userapps[@]} -gt 0 ]]; then
    rm -f "${userapps[@]}"
    log "Removed ${#userapps[@]} stale userapp-*.desktop stub(s)"
  fi

  # Remove dead Wine .desktop entries whose WINEPREFIX points to a deleted /tmp directory
  WINE_APPS_DIR="${TARGET_HOME}/.local/share/applications/wine/Programs"
  if [[ -d "$WINE_APPS_DIR" ]]; then
    while IFS= read -r -d '' wf; do
      wp="$(sed -n 's/.*WINEPREFIX="\(\/tmp\/[^"]*\)".*/\1/p' "$wf" | head -n 1 || true)"
      if [[ -n "$wp" && ! -d "$wp" ]]; then
        rm -f "$wf"
        log "Removed dead /tmp Wine entry: $wf (missing prefix $wp)"
      fi
    done < <(find "$WINE_APPS_DIR" -type f -name '*.desktop' -print0)
    find "${TARGET_HOME}/.local/share/applications/wine" -type d -empty -delete 2>/dev/null || true
  fi

  if [[ -f "${TARGET_HOME}/.local/share/applications/mimeapps.list" ]]; then
    rm -f "${TARGET_HOME}/.local/share/applications/mimeapps.list"
    log "Removed legacy ${TARGET_HOME}/.local/share/applications/mimeapps.list"
  fi

  if [[ -f /usr/share/applications/signal.desktop && -f /usr/share/applications/signal-desktop.desktop ]]; then
    if ! dpkg -S /usr/share/applications/signal.desktop >/dev/null 2>&1; then
      rm -f /usr/share/applications/signal.desktop
      log "Removed unpackaged duplicate /usr/share/applications/signal.desktop"
    fi
  fi
fi

# ------------------------------------------------------------------------------
# 4. Generate or Restore mimeapps.list, sublime_text.desktop, qtlogging & Menus
# ------------------------------------------------------------------------------
step "4/8 Applying Profile (${PROFILE}), qtlogging.ini & KDE Menu Symlinks"
mkdir -p "${TARGET_HOME}/.config/QtProject" "${TARGET_HOME}/.config/menus"
chown "${TARGET_USER}:${TARGET_GROUP}" "${TARGET_HOME}/.config" "${TARGET_HOME}/.config/QtProject" "${TARGET_HOME}/.config/menus"

if [[ "$USE_STATIC" -eq 1 ]]; then
  install_file "${PAYLOAD_DIR}/config/mimeapps.list" \
    "${TARGET_HOME}/.config/mimeapps.list" \
    "${TARGET_USER}:${TARGET_GROUP}" 0644
  install_file "${PAYLOAD_DIR}/applications/sublime_text.desktop" \
    "${TARGET_HOME}/.local/share/applications/sublime_text.desktop" \
    "${TARGET_USER}:${TARGET_GROUP}" 0644
else
  GEN_ARGS=(
    --profiles-dir "$PROFILES_DIR"
    --profile "$PROFILE"
    --home "$TARGET_HOME"
    --out-mimeapps "${TARGET_HOME}/.config/mimeapps.list"
    --out-sublime "${TARGET_HOME}/.local/share/applications/sublime_text.desktop"
  )
  for ov in "${OVERLAYS[@]}"; do
    [[ -n "$ov" ]] && GEN_ARGS+=(--overlay "$ov")
  done
  if [[ -f "${PROFILES_DIR}/local.toml" ]]; then
    log "Detected local override profile: ${PROFILES_DIR}/local.toml"
    GEN_ARGS+=(--overlay local)
  fi
  if [[ -f "${TARGET_HOME}/.config/mimeapps.list" ]]; then
    cp -a "${TARGET_HOME}/.config/mimeapps.list" "${TARGET_HOME}/.config/mimeapps.list.bak.${TIMESTAMP}"
    chown "${TARGET_USER}:${TARGET_GROUP}" "${TARGET_HOME}/.config/mimeapps.list.bak.${TIMESTAMP}"
    GEN_ARGS+=(--preserve "${TARGET_HOME}/.config/mimeapps.list")
  fi
  python3 "${BIN_DIR}/mrmime_gen.py" "${GEN_ARGS[@]}"
  chown "${TARGET_USER}:${TARGET_GROUP}" \
    "${TARGET_HOME}/.config/mimeapps.list" \
    "${TARGET_HOME}/.local/share/applications/sublime_text.desktop"
fi

install_file "${PAYLOAD_DIR}/config/qtlogging.ini" \
  "${TARGET_HOME}/.config/QtProject/qtlogging.ini" \
  "${TARGET_USER}:${TARGET_GROUP}" 0644

if [[ -f /etc/xdg/menus/plasma-applications.menu ]]; then
  ln -sfn plasma-applications.menu /etc/xdg/menus/applications.menu
  log "Ensured symlink /etc/xdg/menus/applications.menu -> plasma-applications.menu"
  ln -sfn /etc/xdg/menus/plasma-applications.menu "${TARGET_HOME}/.config/menus/applications.menu"
  chown -h "${TARGET_USER}:${TARGET_GROUP}" "${TARGET_HOME}/.config/menus/applications.menu"
  log "Ensured symlink ${TARGET_HOME}/.config/menus/applications.menu -> /etc/xdg/menus/plasma-applications.menu"
fi

# ------------------------------------------------------------------------------
# 5. Install APT Auto-Heal Hook & Systemd User Audit Timer (Module 1)
# ------------------------------------------------------------------------------
if [[ "$NO_HOOKS" -eq 0 ]]; then
  step "5/8 Installing APT Auto-Heal Hook & Daily Audit Timer"
  install -d -m 0755 /usr/local/libexec /etc/apt/apt.conf.d
  install -m 0755 "${HOOKS_DIR}/mrmime-apt-heal.sh" /usr/local/libexec/mrmime-apt-heal
  install -m 0644 "${HOOKS_DIR}/99-mrmime" /etc/apt/apt.conf.d/99-mrmime
  log "Installed /etc/apt/apt.conf.d/99-mrmime -> /usr/local/libexec/mrmime-apt-heal"

  USER_SYSTEMD_DIR="${TARGET_HOME}/.config/systemd/user"
  mkdir -p "$USER_SYSTEMD_DIR"
  install -m 0644 "${HOOKS_DIR}/mrmime-audit.service" "${USER_SYSTEMD_DIR}/mrmime-audit.service"
  install -m 0644 "${HOOKS_DIR}/mrmime-audit.timer" "${USER_SYSTEMD_DIR}/mrmime-audit.timer"
  chown -R "${TARGET_USER}:${TARGET_GROUP}" "${TARGET_HOME}/.config/systemd"
  if run_as_user systemctl --user daemon-reload >/dev/null 2>&1; then
    run_as_user systemctl --user enable --now mrmime-audit.timer >/dev/null 2>&1 || true
    log "Enabled systemd user timer: mrmime-audit.timer"
  else
    log "Installed systemd user unit files (timer will activate when systemd --user bus is available)"
  fi
else
  step "5/8 Skipping Hooks Installation (--no-hooks)"
fi

# ------------------------------------------------------------------------------
# 6. Session & Thumbnailer Hygiene (Module 5)
# ------------------------------------------------------------------------------
step "6/8 Session & Thumbnailer Hygiene"
if [[ "$NO_THUMBNAILS" -eq 0 ]]; then
  run_as_user "${BIN_DIR}/session_hygiene.sh" --configure-thumbnails
else
  log "Skipping thumbnailer configuration (--no-thumbnails)"
fi

if [[ "$FIX_XSESSION" -eq 1 ]]; then
  run_as_user "${BIN_DIR}/session_hygiene.sh" --fix-xsession
fi

# ------------------------------------------------------------------------------
# 7. Rebuild Desktop & KDE Sycoca Caches (+ Optional Live Daemon Reload)
# ------------------------------------------------------------------------------
step "7/8 Rebuilding Desktop & KDE Sycoca Caches"
update-desktop-database /usr/share/applications 2>&1 || true
[[ -d /usr/local/share/applications ]] && update-desktop-database /usr/local/share/applications 2>&1 || true

chown -R "${TARGET_USER}:${TARGET_GROUP}" \
  "${TARGET_HOME}/.local/share/mime" \
  "${TARGET_HOME}/.local/share/applications" \
  "${TARGET_HOME}/.config/QtProject"

run_as_user update-desktop-database "${TARGET_HOME}/.local/share/applications"
log "Updated system & user desktop databases"

rm -f "${TARGET_HOME}/.cache"/ksycoca*
if command -v kbuildsycoca6 >/dev/null 2>&1; then
  log "Running kbuildsycoca6 --noincremental as ${TARGET_USER}..."
  run_as_user kbuildsycoca6 --noincremental
fi
if command -v kbuildsycoca5 >/dev/null 2>&1; then
  log "Running kbuildsycoca5 --noincremental as ${TARGET_USER}..."
  run_as_user kbuildsycoca5 --noincremental
fi

if [[ "$RELOAD_DAEMONS" -eq 1 ]]; then
  run_as_user "${BIN_DIR}/session_hygiene.sh" --reload-daemons
fi

# ------------------------------------------------------------------------------
# 8. Verification Suite (Standard + Sec/RE + Audit)
# ------------------------------------------------------------------------------
if [[ "$SKIP_VERIFY" -eq 0 ]]; then
  step "8/8 Verifying MIME Types, Magic Collisions, Sec/RE Pack & Drift Audit"

  SEC_RE_ACTIVE=0
  if [[ "$PROFILE" == *"sec-re"* ]] || printf '%s\n' "${OVERLAYS[@]:-}" | grep -qx 'sec-re'; then
    SEC_RE_ACTIVE=1
  fi

  run_as_user env MRMIME_SEC_RE="$SEC_RE_ACTIVE" python3 - <<'PYEOF'
import os, subprocess, tempfile, sys

sec_re = os.environ.get("MRMIME_SEC_RE") == "1"

cases = [
    ("empty.txt", b"", "sublime_text.desktop"),
    ("plain.txt", b"hello world\n", "sublime_text.desktop"),
    ("app.ts", b"export const x: number = 42;\n", "sublime_text.desktop"),
    ("mod.mts", b"export function foo(): void {}\n", "sublime_text.desktop"),
    ("app.tsx", b"export const App = () => <div>Hi</div>;\n", "sublime_text.desktop"),
    ("real_video.ts", (b"\x47\x40\x00\x10" + b"\x00"*184)*6, "vlc.desktop"),
    ("go.mod", b"module example.com/app\n\ngo 1.22\n", "sublime_text.desktop"),
    ("doc.mdx", b"# Hello\n\n<Component />\n", "sublime_text.desktop"),
    ("script.as", b"package { public class Foo {} }\n", "sublime_text.desktop"),
    ("id_ed25519.pub", b"ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAITest user@host\n", "sublime_text.desktop"),
    ("ole.pub", b"\xd0\xcf\x11\xe0\xa1\xb1\x1a\xe1" + b"\x00"*64, "libreoffice-draw.desktop"),
    ("priv.key", b"-----BEGIN OPENSSH PRIVATE KEY-----\nAAAA\n-----END OPENSSH PRIVATE KEY-----\n", "sublime_text.desktop"),
    ("cert.pem", b"-----BEGIN CERTIFICATE-----\nMIIB\n-----END CERTIFICATE-----\n", "sublime_text.desktop"),
    ("cert.crt", b"-----BEGIN CERTIFICATE-----\nMIIB\n-----END CERTIFICATE-----\n", "sublime_text.desktop"),
    ("req.csr", b"-----BEGIN CERTIFICATE REQUEST-----\nMIIB\n-----END CERTIFICATE REQUEST-----\n", "sublime_text.desktop"),
    ("backup.bak", b"old config\n", "sublime_text.desktop"),
    ("crash.dmp", b"MDMP\x93\xa7\x00\x00" + b"\x00"*64, "org.kde.okteta.desktop"),
    ("capture.dmp", b"\xd4\xc3\xb2\xa1\x02\x00\x04\x00" + b"\x00"*32, "org.wireshark.Wireshark.desktop"),
    ("data.sqlite", b"SQLite format 3\x00" + b"\x00"*84, "sqlitebrowser.desktop"),
    ("part.stl", b"solid cube\nendsolid cube\n", "f3d.desktop"),
    ("help.chm", b"ITSF\x03\x00\x00\x00" + b"\x00"*32, "kchmviewer.desktop"),
    ("font.ttf", b"\x00\x01\x00\x00" + b"\x00"*32, "org.kde.kfontview.desktop"),
    ("diagram.vsdx", b"PK\x03\x04" + b"\x00"*32, "libreoffice-draw.desktop"),
    ("book.azw3", b"test\n", "okularApplication_mobi.desktop"),
    ("book.epub", b"PK\x03\x04" + b"\x00"*32, "okularApplication_epub.desktop"),
    ("page.mhtml", b"From: <Saved>\nMIME-Version: 1.0\n", "google-chrome.desktop"),
    ("raw.bin", b"\x00\x01\x02\xff\xfe\x00\x00\x99"*8, "org.kde.okteta.desktop"),
    ("capture.rdc", b"RDOC\x00\x00\x00\x00" + b"\x00"*32, "renderdoc.desktop"),
    ("sound.wav", b"RIFF$\x00\x00\x00WAVEfmt ", "vlc.desktop"),
    # Sec/RE custom MIME types (always installed via sec-re-types.xml)
    ("trace.har", b'{"log":{"version":"1.2"}}\n', "sublime_text.desktop"),
    ("intel.stix", b'{"type":"bundle"}\n', "sublime_text.desktop"),
    ("ids.rules", b'alert tcp any any -> any any (msg:"test"; sid:1;)\n', "sublime_text.desktop"),
    ("detect.sigma.yml", b"title: Test\nstatus: test\n", "sublime_text.desktop"),
    ("net.zeek", b"event zeek_init() {}\n", "sublime_text.desktop"),
    ("dropper.hta", b"<script>alert(1)</script>\n", "sublime_text.desktop"),
    ("app.ipa", b"PK\x03\x04" + b"\x00"*32, "peazip.desktop"),
]
if sec_re:
    cases.extend([
        ("sample.i64", b"IDA2" + b"\x00"*32, "org.kde.okteta.desktop"),
        ("logs.evtx", b"ElfFile\x00" + b"\x00"*32, "org.kde.okteta.desktop"),
        ("boot.uf2", b"UF2\n" + b"\x00"*32, "org.kde.okteta.desktop"),
        ("classes.dex", b"dex\n035\x00" + b"\x00"*32, "org.kde.okteta.desktop"),
        ("sample.exe", b"MZ\x90\x00" + b"\x00"*64, "org.kde.okteta.desktop"),
    ])

failures = 0
with tempfile.TemporaryDirectory() as td:
    for fn, data, expected in cases:
        p = os.path.join(td, fn)
        with open(p, "wb") as f:
            f.write(data)
        mt = subprocess.run(["xdg-mime", "query", "filetype", p], text=True, capture_output=True).stdout.strip() or "application/octet-stream"
        dft = subprocess.run(["xdg-mime", "query", "default", mt], text=True, capture_output=True).stdout.strip()
        gio_dft = ""
        if subprocess.run(["which", "gio"], capture_output=True).returncode == 0:
            gio_out = subprocess.run(["gio", "info", "-a", "standard::content-type", p], text=True, capture_output=True).stdout
            gio_mt = next((l.split("content-type:", 1)[1].strip() for l in gio_out.splitlines() if "content-type:" in l), mt)
            gio_mime = subprocess.run(["gio", "mime", gio_mt], text=True, capture_output=True).stdout.splitlines()
            gio_dft = gio_mime[0].split()[-1].strip() if gio_mime else ""
        ok = (dft == expected)
        if not ok:
            failures += 1
        status = "PASS" if ok else "FAIL"
        print(f"  [{status}] {fn:18s} -> {mt:44s} -> KDE:{dft} | GIO:{gio_dft}")

print(f"\nVerification summary: {len(cases) - failures}/{len(cases)} passed, {failures} failed")
sys.exit(1 if failures else 0)
PYEOF

  echo ""
  run_as_user "${SCRIPT_DIR}/audit.sh"
else
  step "8/8 Skipping Verification (--skip-verify)"
fi

step "MrMIME v2 Restore Complete"
log "Full log saved to: $LOG_FILE"
log "CLI installed at : /usr/local/bin/mrmime"
if [[ "$RELOAD_DAEMONS" -eq 0 ]]; then
  log "Tip: run 'mrmime reload' to flush stale mime.cache FDs in background kded6/portal daemons without closing Dolphin."
fi
