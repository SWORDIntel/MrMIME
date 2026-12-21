# MrMIME

> **Declarative Linux MIME-type, desktop-handler, URI-scheme, and KDE Sycoca restoration & debugging toolkit — with Sublime Text (`subl`) as the default code/text editor and an optional safe-by-default Security/RE triage overlay.**

[![Platform](https://img.shields.io/badge/platform-Debian%20%7C%20Ubuntu%20%7C%20Linux-blue)](#requirements)
[![Desktop](https://img.shields.io/badge/desktop-KDE%20Plasma%206%20%7C%20COSMIC%20%7C%20XDG-informational)](#profiles--overlays)
[![Shell + Python](https://img.shields.io/badge/stack-Bash%20%2B%20Python%203.11%2B%20(stdlib)-brightgreen)](#architecture)
[![License: SRSL-1.2](https://img.shields.io/badge/license-SRSL--1.2-orange.svg)](LICENSE)

---

## Why MrMIME?

Linux desktop MIME resolution breaks silently in dozens of ways across `shared-mime-info`, KDE Frameworks (`kbuildsycoca6` / KIO), and GTK/Electron (`gio`). MrMIME fixes them deterministically, verifies KDE + GIO parity, and keeps them healed across `apt` upgrades:

| Common Linux / KDE / XDG Issue | How MrMIME Fixes It |
|---|---|
| `kf.service.sycoca: Service type not found: "application/x-renderdoc-capture"` | Installs & compiles `/usr/local/share/mime/packages/renderdoc-capture.xml` system-wide (`update-mime-database /usr/local/share/mime`). |
| `kf.service.services: .../xfreerdp3-file.desktop references the action "Edit" but doesn't define it` | Strips broken `Actions=Edit;`, adds durable user override, and auto-heals future `freerdp3-x11` upgrades via an APT `DPkg::Post-Invoke` hook. |
| `.ts`, `.mts`, `.tsx` hijacked by Qt Linguist / VLC / Tiled | Defines `text/x-typescript` & `text/x-tsx` with balanced glob weights so text code opens in Sublime Text while binary MPEG-2 TS (`0x47` magic) still opens in VLC. |
| `go.mod` opens in VLC (`audio/x-mod`) | Adds case-sensitive `go.mod` / `go.sum` (`text/x-go-mod`) without breaking Amiga tracker `.mod` magic. |
| SSH `.pub` opens in LibreOffice Draw; PEM `.key` opens in LibreOffice Impress | Adds SSH public-key & PEM magic/glob rules so keys open in Sublime Text while OLE2 `.pub` and Keynote `.key` continue working via magic. |
| Windows `.dmp` crash dumps hijack to Wireshark (`*.dmp` PCAP glob) | Adds `MDMP` magic (`application/x-ms-minidump` → Okteta) while real PCAP `.dmp` files still open in Wireshark. |
| `.wav` unmapped (`audio/vnd.wave`), `.sqlite`/`.stl`/`.chm`/`.epub` missing viewers | Installs `okular-extra-backends`, `sqlitebrowser`, `f3d`, `kchmviewer` and maps every canonical MIME type cleanly. |
| `kf.kio.core.connection` disconnect log spam | Installs scoped `~/.config/QtProject/qtlogging.ini` rules. |
| Stale `userapp-*.desktop` clutter & dead `/tmp` Wine entries | Purges stale stubs & dead `/tmp` Wine prefixes and binds URI schemes to real `.desktop` entries. |
| Running KDE daemons keep old deleted `mime.cache` / `ksycoca6` FDs | `mrmime reload` safely refreshes background `kded6` / `xdg-desktop-portal-kde` without closing interactive Dolphin windows. |

---

## Architecture

MrMIME is organized into 5 composable modules with **zero third-party Python dependencies** (Python 3.11+ stdlib `tomllib` only):

```text
MrMIME/
├── install.sh                    # Sudo installer (deps + restore + hooks + thumbnails + verify -> console & log)
├── restore.sh                    # Core idempotent restorer with profile synthesis & verification suite
├── audit.sh                      # Read-only drift, desktop, scheme, sycoca, stale-FD & session auditor
├── snapshot.sh                   # Re-snapshots live configs back into payload/
├── mrmime                        # Unified CLI entrypoint (linked to /usr/local/bin/mrmime)
├── bin/
│   ├── logging.sh                # Deterministic FIFO + line-buffered tee dual console/log helper
│   ├── mrmime_gen.py             # Declarative TOML profile -> mimeapps.list + sublime_text.desktop generator
│   ├── mrmime_cli.py             # CLI engine for inspect, set, and audit
│   └── session_hygiene.sh        # Live KDE daemon reload, KF6 thumbnailer setup, ~/.xsession D-Bus repair
├── profiles/
│   ├── base.toml                 # Cross-desktop role fallback chains & auto-assignment rules
│   ├── kde.toml                  # KDE Plasma 6 native profile (Dolphin, Gwenview, Okular, Discover, Okteta)
│   ├── cosmic.toml               # COSMIC desktop profile
│   ├── minimal.toml              # Lightweight / fresh VM profile
│   └── sec-re.toml               # Safe-by-default Security / Forensics / RE overlay
├── hooks/
│   ├── 99-mrmime                 # /etc/apt/apt.conf.d/99-mrmime DPkg::Post-Invoke hook
│   ├── mrmime-apt-heal.sh        # /usr/local/libexec/mrmime-apt-heal (console + /var/log/mrmime-apt-heal.log)
│   ├── mrmime-audit.service      # systemd --user oneshot drift audit
│   └── mrmime-audit.timer        # systemd --user daily timer
├── payload/
│   ├── mime/                     # dev-text-types.xml, sec-re-types.xml, peazip-pea.xml, renderdoc-capture.xml
│   ├── applications/             # sublime_text.desktop, xfreerdp3-file.desktop
│   └── config/                   # Generic fallback mimeapps.list + qtlogging.ini
└── logs/                         # Timestamped install/restore/audit/snapshot logs (gitignored)
```

---

## Quick Start

```bash
git clone https://github.com/SWORDIntel/MrMIME.git
cd MrMIME

# Full install (auto-elevates via sudo, installs apt deps + Sublime repo if missing,
# links /usr/local/bin/mrmime, applies KDE profile, installs hooks & thumbnails, verifies)
sudo ./install.sh

# Full install with the safe-by-default Security / Forensics / RE overlay
sudo ./install.sh --profile kde --overlay sec-re
```

Every installer, restore, audit, and snapshot run streams live output to **both the console and a timestamped log file** under `logs/` (owned by the target desktop user), with convenience symlinks at `logs/latest-install.log`, `logs/latest.log`, `logs/latest-audit.log`, and `/var/log/mrmime.log`.

---

## CLI Reference (`/usr/local/bin/mrmime`)

Once installed, `mrmime` is available globally:

```bash
# Inspect MIME resolution, glob weights, inheritance, KDE vs GIO parity, desktop Exec & mimeapps precedence
mrmime inspect app.tsx
mrmime inspect rdp://10.0.0.5
mrmime inspect /path/to/sample.dmp
mrmime inspect detect.sigma.yml --json

# Rebind a file, extension, MIME type, or URI scheme and rebuild desktop + ksycoca6 caches
mrmime set .yaml subl
mrmime set application/vnd.sqlite3 sqlite
mrmime set rdp:// remmina

# Read-only drift & health audit (exits 0 if clean, 1 if actionable issues found)
mrmime audit
mrmime audit --json

# Synthesize a mimeapps.list from profiles without applying it
mrmime gen --profile cosmic --out-mimeapps /tmp/mimeapps.list
mrmime gen --profile kde --overlay sec-re

# Live KDE runtime & session hygiene
mrmime status                         # Show stale mime.cache/ksycoca FDs, duplicate daemons, .xsession, thumbnails
mrmime reload                         # Safely restart background kded6/portal daemons (preserves open Dolphin windows)
mrmime thumbnails                     # Enable all installed KF6/Dolphin thumbnailers (50 MB local / 10 MB remote)
mrmime fix-xsession                   # Back up ~/.xsession and remove dbus-run-session wrapper

# View or list logs
mrmime logs list
mrmime logs install
mrmime logs audit
mrmime logs apt

# Re-snapshot live system/user configs into payload/
mrmime snapshot
```

### Installer / Restore Flags

```bash
sudo ./install.sh [OPTIONS]

  --profile <name>     Base profile: kde (default), cosmic, minimal (shorthand: kde+sec-re)
  --overlay <name>     Composable overlay (repeatable, e.g. --overlay sec-re)
  --static             Restore static payload/config/mimeapps.list instead of profile synthesis
  --skip-deps          Skip apt-get dependency installation
  --skip-verify        Skip post-install 36-case KDE/GIO verification suite
  --no-cleanup         Keep existing userapp-*.desktop and legacy files
  --no-hooks           Skip APT auto-heal hook & systemd daily audit timer
  --no-thumbnails      Skip KF6/Dolphin thumbnailer plugin configuration
  --reload-daemons     Restart background kded6/portal daemons after install
  --fix-xsession       Remove dbus-run-session from ~/.xsession (creates timestamped backup)
  --user <name>        Target non-root user (defaults to $SUDO_USER or repo owner)
  --log <path>         Custom log file path
```

---

## Profiles & Overlays

Profiles in `profiles/*.toml` declare ordered fallback lists per role (`editor`, `image`, `archive`, `pdf`, `sqlite`, `model3d`, etc.). At install time, `bin/mrmime_gen.py` inspects the host's installed `.desktop` files and picks the **first installed handler** as the default while adding remaining installed alternatives to `[Added Associations]` ("Open With") — guaranteeing zero dangling desktop references across hosts.

- **`kde`** — Dolphin, Gwenview, Okular, Discover, Transmission-Qt, Okteta, VLC, PeaZip/Ark, Sublime Text.
- **`cosmic`** — COSMIC Viewer/Store with Dolphin/CosmicFiles fallback and Sublime Text.
- **`minimal`** — Fresh VM / lightweight desktop fallback chain.
- **`sec-re` (overlay)** — Safe-by-default triage for security, forensics, and reverse-engineering workflows:
  - Routes Windows executables/DLLs/MSIs/shortcuts (`.exe`, `.dll`, `.msi`, `.lnk`) to **Okteta** (hex viewer) instead of accidental Wine execution, while keeping `wine.desktop` in **Open With**.
  - Routes Windows script artifacts (`.hta`, `.wsf`, `.vbs`, `.bat`, `.ps1`) to **Sublime Text**.
  - Adds custom MIME types & magic via `payload/mime/sec-re-types.xml` for IDA (`.idb`/`.i64`), Binary Ninja (`.bndb`), Ghidra (`.gpr`/`.gzf`), radare2 (`.r2`), memory images (`.vmem`/`.lime`), Windows Event Logs (`.evtx`), firmware images (`.uf2`, `.rom`, `.ihex`, `.srec`), HAR/STIX/Suricata/Sigma/Zeek rules, Android DEX/ADB backups, and iOS IPAs.
- **Personal local overrides (gitignored)**: Drop a `profiles/local.toml` file into `profiles/` to override any role or URI scheme on your own workstation without modifying tracked files; `restore.sh` automatically detects and applies it.

---

## Requirements & Notes

- **OS**: Debian 12/13, Ubuntu 22.04+, or derivatives with `apt-get`, `shared-mime-info`, `desktop-file-utils`, `xdg-utils`, and Python 3.11+.
- **Qt 6.8.2 `QThreadStorage` exit warning**: On Debian 13 (`libqt6core6t64 6.8.2`), KIO workers may still emit `QThreadStorage: Thread 0x... exited after QThreadStorage N destroyed` on exit (upstream `QTBUG-131892`); this is harmless and cannot be filtered via `qtlogging.ini`.
- **Applying changes to already-open apps**: Newly launched apps pick up updated MIME/sycoca caches immediately; run `mrmime reload` (or log out/in) to refresh already-running background `kded6` / portal daemons.

---

## License

Licensed under the [SWORD Restricted Source Licence (SRSL-1.2)](LICENSE) (`LicenseRef-SRSL-1.2`). Free for eligible non-commercial personal, educational, and independent research use; commercial or institutional exploitation requires a separate written agreement with SWORD Intelligence.
