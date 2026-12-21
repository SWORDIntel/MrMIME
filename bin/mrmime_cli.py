#!/usr/bin/env python3
"""
MrMIME CLI Engine — Modules 1 & 3:
  - inspect <file|ext|mime|uri>  : Full KDE/GIO/magic/glob/desktop/precedence debugger
  - set <file|ext|mime|uri> <app>: Rebind default handler & rebuild caches in one shot
  - audit [--json]               : Read-only drift, desktop, scheme, sycoca, FD & session audit
"""

from __future__ import annotations

import argparse
import configparser
import fnmatch
import json
import os
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path
from typing import Any

APP_ALIASES: dict[str, str] = {
    "subl": "sublime_text.desktop",
    "sublime": "sublime_text.desktop",
    "kate": "org.kde.kate.desktop",
    "okteta": "org.kde.okteta.desktop",
    "vlc": "vlc.desktop",
    "gwenview": "org.kde.gwenview.desktop",
    "peazip": "peazip.desktop",
    "ark": "org.kde.ark.desktop",
    "okular": "okularApplication_pdf.desktop",
    "chrome": "google-chrome.desktop",
    "firefox": "firefox-esr.desktop",
    "dolphin": "org.kde.dolphin.desktop",
    "f3d": "f3d.desktop",
    "sqlitebrowser": "sqlitebrowser.desktop",
    "sqlite": "sqlitebrowser.desktop",
    "kchmviewer": "kchmviewer.desktop",
    "wireshark": "org.wireshark.Wireshark.desktop",
    "remmina": "org.remmina.Remmina.desktop",
    "wine": "wine.desktop",
    "betterbird": "betterbird.desktop",
    "kfontview": "org.kde.kfontview.desktop",
    "discover": "org.kde.discover.desktop",
    "transmission": "transmission-qt.desktop",
    "renderdoc": "renderdoc.desktop",
    "writer": "libreoffice-writer.desktop",
    "calc": "libreoffice-calc.desktop",
    "impress": "libreoffice-impress.desktop",
    "draw": "libreoffice-draw.desktop",
}


def desktop_search_dirs(home: Path) -> list[Path]:
    return [
        home / ".local/share/applications",
        Path("/usr/local/share/applications"),
        Path("/usr/share/applications"),
        home / ".local/share/flatpak/exports/share/applications",
        Path("/var/lib/flatpak/exports/share/applications"),
    ]


def mimeapps_search_paths(home: Path) -> list[Path]:
    desktops = [d.lower() for d in os.environ.get("XDG_CURRENT_DESKTOP", "KDE").split(":") if d]
    paths: list[Path] = []
    for d in desktops:
        paths.append(home / f".config/{d}-mimeapps.list")
    paths.append(home / ".config/mimeapps.list")
    for d in desktops:
        paths.append(home / f".local/share/applications/{d}-mimeapps.list")
    paths.append(home / ".local/share/applications/mimeapps.list")
    for d in desktops:
        paths.append(Path(f"/etc/xdg/{d}-mimeapps.list"))
    paths.append(Path("/etc/xdg/mimeapps.list"))
    for d in desktops:
        paths.append(Path(f"/usr/share/applications/{d}-mimeapps.list"))
    paths.append(Path("/usr/share/applications/mimeapps.list"))
    return paths


def find_desktop_file(desktop_id: str, home: Path) -> Path | None:
    for d in desktop_search_dirs(home):
        p = d / desktop_id
        if p.is_file():
            return p
    return None


def read_desktop_summary(path: Path) -> dict[str, Any]:
    cp = configparser.RawConfigParser(interpolation=None, strict=False)
    cp.read(path, encoding="utf-8")
    name = cp.get("Desktop Entry", "Name", fallback="")
    exec_line = cp.get("Desktop Entry", "Exec", fallback="")
    try_exec = cp.get("Desktop Entry", "TryExec", fallback="")
    bin_ok = False
    bin_path = ""
    if try_exec:
        resolved = shutil.which(try_exec) or (try_exec if Path(try_exec).exists() else "")
        bin_ok = bool(resolved)
        bin_path = resolved
    elif exec_line:
        try:
            tokens = shlex.split(exec_line)
            cmd = tokens[0] if tokens else ""
            if cmd == "env":
                for t in tokens[1:]:
                    if "=" not in t and not t.startswith("-"):
                        cmd = t
                        break
            resolved = shutil.which(cmd) or (cmd if Path(cmd).exists() else "")
            bin_ok = bool(resolved)
            bin_path = resolved
        except ValueError:
            bin_ok = False
    return {
        "path": str(path),
        "name": name,
        "exec": exec_line,
        "binary_exists": bin_ok,
        "binary_resolved": bin_path,
    }


def find_glob_matches(filename: str, home: Path) -> list[dict[str, Any]]:
    matches: list[dict[str, Any]] = []
    for mdir in [home / ".local/share/mime", Path("/usr/local/share/mime"), Path("/usr/share/mime")]:
        g2 = mdir / "globs2"
        if not g2.is_file():
            continue
        for line in g2.read_text(encoding="utf-8", errors="ignore").splitlines():
            if not line or line.startswith("#"):
                continue
            parts = line.split(":")
            if len(parts) < 3:
                continue
            weight, mt, pattern = int(parts[0]), parts[1], parts[2]
            flags = parts[3] if len(parts) > 3 else ""
            cs = "cs" in flags
            matched = fnmatch.fnmatchcase(filename, pattern) if cs else fnmatch.fnmatchcase(filename.lower(), pattern.lower())
            if matched:
                matches.append({"source": str(mdir), "weight": weight, "mime": mt, "pattern": pattern, "case_sensitive": cs})
    matches.sort(key=lambda x: (-x["weight"], x["source"]))
    return matches


def find_mime_lineage(mt: str, home: Path) -> tuple[list[str], list[str]]:
    parents: dict[str, set[str]] = {}
    aliases: list[str] = []
    for mdir in [home / ".local/share/mime", Path("/usr/local/share/mime"), Path("/usr/share/mime")]:
        sf = mdir / "subclasses"
        if sf.is_file():
            for line in sf.read_text(encoding="utf-8", errors="ignore").splitlines():
                p = line.strip().split()
                if len(p) == 2:
                    parents.setdefault(p[0], set()).add(p[1])
        af = mdir / "aliases"
        if af.is_file():
            for line in af.read_text(encoding="utf-8", errors="ignore").splitlines():
                p = line.strip().split()
                if len(p) == 2 and (p[0] == mt or p[1] == mt):
                    other = p[1] if p[0] == mt else p[0]
                    if other not in aliases:
                        aliases.append(other)
    chain: list[str] = []
    frontier = [mt]
    seen = {mt}
    while frontier:
        cur = frontier.pop(0)
        for par in sorted(parents.get(cur, ())):
            if par not in seen:
                seen.add(par)
                chain.append(par)
                frontier.append(par)
    return chain, aliases


def trace_mimeapps_layers(mt: str, home: Path) -> list[dict[str, str]]:
    hits: list[dict[str, str]] = []
    for p in mimeapps_search_paths(home):
        if not p.is_file():
            continue
        sec = None
        for line in p.read_text(encoding="utf-8", errors="ignore").splitlines():
            s = line.strip()
            if s.startswith("[") and s.endswith("]"):
                sec = s[1:-1]
                continue
            if "=" in s and sec in ("Default Applications", "Added Associations"):
                k, v = s.split("=", 1)
                if k.strip() == mt:
                    hits.append({"file": str(p), "section": sec, "value": v.strip()})
    return hits


def run_cmd(cmd: list[str]) -> str:
    env = os.environ.copy()
    env.setdefault("KDE_SESSION_VERSION", "6")
    env.setdefault("KDE_FULL_SESSION", "true")
    if not env.get("DISPLAY") and not env.get("WAYLAND_DISPLAY"):
        env.setdefault("QT_QPA_PLATFORM", "offscreen")
    r = subprocess.run(cmd, text=True, capture_output=True, env=env)
    return r.stdout.strip()


def resolve_target_to_mime(target: str, home: Path) -> dict[str, Any]:
    info: dict[str, Any] = {"input": target, "kind": "unknown", "filename": None}
    p = Path(target)
    if p.exists():
        info["kind"] = "file"
        info["filename"] = p.name
        info["xdg_mime"] = run_cmd(["xdg-mime", "query", "filetype", str(p)]) or "application/octet-stream"
        info["kmimetypefinder"] = run_cmd(["kmimetypefinder", str(p)]) if shutil.which("kmimetypefinder") else ""
        info["file_cmd"] = run_cmd(["file", "--brief", "--mime-type", str(p)]) if shutil.which("file") else ""
        if shutil.which("gio"):
            go = run_cmd(["gio", "info", "-a", "standard::content-type", str(p)])
            info["gio_mime"] = next((l.split("content-type:", 1)[1].strip() for l in go.splitlines() if "content-type:" in l), "")
        info["mime"] = info["xdg_mime"]
        return info

    # URI scheme like https://..., tuta://..., rdp://...
    m = re.match(r"^([a-zA-Z][a-zA-Z0-9+.-]*)://", target)
    if m:
        scheme = m.group(1).lower()
        info["kind"] = "uri"
        info["mime"] = f"x-scheme-handler/{scheme}"
        return info

    # Direct MIME type like text/x-python or x-scheme-handler/tuta
    if "/" in target and not target.startswith("."):
        info["kind"] = "mime"
        info["mime"] = target.strip()
        return info

    # Extension or filename like .tsx, tsx, go.mod, Dockerfile
    fname = f"sample{target}" if target.startswith(".") else (target if "." in target or target[0].isupper() else f"sample.{target}")
    info["kind"] = "extension"
    info["filename"] = fname
    with tempfile.TemporaryDirectory() as td:
        tp = Path(td) / fname
        tp.write_text("sample content\n", encoding="utf-8")
        info["xdg_mime"] = run_cmd(["xdg-mime", "query", "filetype", str(tp)]) or "application/octet-stream"
        info["kmimetypefinder"] = run_cmd(["kmimetypefinder", str(tp)]) if shutil.which("kmimetypefinder") else ""
        if shutil.which("gio"):
            go = run_cmd(["gio", "info", "-a", "standard::content-type", str(tp)])
            info["gio_mime"] = next((l.split("content-type:", 1)[1].strip() for l in go.splitlines() if "content-type:" in l), "")
        info["mime"] = info["xdg_mime"]
    return info


def cmd_inspect(args: argparse.Namespace) -> int:
    home = Path.home()
    info = resolve_target_to_mime(args.target, home)
    mt = info["mime"]
    kde_dft = run_cmd(["xdg-mime", "query", "default", mt])
    gio_dft = ""
    if shutil.which("gio"):
        gm = run_cmd(["gio", "mime", info.get("gio_mime") or mt]).splitlines()
        if gm:
            gio_dft = gm[0].split()[-1].strip()

    parents, aliases = find_mime_lineage(mt, home)
    globs = find_glob_matches(info["filename"], home) if info.get("filename") else []
    layers = trace_mimeapps_layers(mt, home)
    desktop_path = find_desktop_file(kde_dft, home) if kde_dft else None
    desktop_meta = read_desktop_summary(desktop_path) if desktop_path else None

    result = {
        **info,
        "kde_default": kde_dft,
        "gio_default": gio_dft,
        "desktop": desktop_meta,
        "subclasses": parents,
        "aliases": aliases,
        "glob_matches": globs,
        "mimeapps_layers": layers,
    }

    if args.json:
        print(json.dumps(result, indent=2))
        return 0

    print(f"Target           : {args.target} ({info['kind']})")
    print(f"Resolved MIME    : {mt}")
    if info.get("kmimetypefinder"):
        print(f"kmimetypefinder  : {info['kmimetypefinder']}")
    if info.get("gio_mime"):
        print(f"GIO content-type : {info['gio_mime']}")
    if info.get("file_cmd"):
        print(f"file --mime-type : {info['file_cmd']}")
    if parents:
        print(f"Inherits from    : {' -> '.join(parents)}")
    if aliases:
        print(f"Aliases          : {', '.join(aliases)}")
    print(f"KDE default      : {kde_dft or '<NONE>'}")
    if gio_dft:
        parity = "MATCH" if gio_dft == kde_dft else "DIFFERS!"
        print(f"GIO default      : {gio_dft} [{parity}]")
    if desktop_meta:
        status = "OK" if desktop_meta["binary_exists"] else "MISSING BINARY!"
        print(f"Desktop file     : {desktop_meta['path']} ({desktop_meta['name']})")
        print(f"Exec             : {desktop_meta['exec']} [{status}]")
    if globs:
        print("\nMatching glob rules (highest weight first):")
        for g in globs[:10]:
            cs = " [cs]" if g["case_sensitive"] else ""
            print(f"  w={g['weight']:<3d} {g['pattern']:<18s} -> {g['mime']:<38s} ({g['source']}){cs}")
    if layers:
        print("\nmimeapps.list precedence matches:")
        for l in layers:
            print(f"  {l['file']} [{l['section']}] = {l['value']}")
    return 0


def cmd_set(args: argparse.Namespace) -> int:
    home = Path.home()
    info = resolve_target_to_mime(args.target, home)
    mt = info["mime"]
    app = APP_ALIASES.get(args.app.lower(), args.app)
    if not app.endswith(".desktop"):
        app += ".desktop"

    dp = find_desktop_file(app, home)
    if not dp:
        print(f"ERROR: Desktop file '{app}' not found in standard XDG application directories.", file=sys.stderr)
        return 1

    mimeapps = home / ".config/mimeapps.list"
    sections: dict[str, dict[str, str]] = {"Default Applications": {}, "Added Associations": {}, "Removed Associations": {}}
    if mimeapps.is_file():
        cur = None
        for line in mimeapps.read_text(encoding="utf-8", errors="ignore").splitlines():
            s = line.strip()
            if not s or s.startswith("#"):
                continue
            if s.startswith("[") and s.endswith("]"):
                cur = s[1:-1]
                sections.setdefault(cur, {})
                continue
            if "=" in s and cur is not None:
                k, v = s.split("=", 1)
                sections[cur][k.strip()] = v.strip()

    old = sections["Default Applications"].get(mt, "<NONE>")
    sections["Default Applications"][mt] = app
    cur_added = [x.strip() for x in sections["Added Associations"].get(mt, "").split(";") if x.strip()]
    new_added = [app] + [x for x in cur_added if x != app]
    sections["Added Associations"][mt] = ";".join(new_added) + ";"

    out = ["[Default Applications]"]
    for k in sorted(sections["Default Applications"]):
        out.append(f"{k}={sections['Default Applications'][k]}")
    out.append("")
    out.append("[Added Associations]")
    for k in sorted(sections["Added Associations"]):
        out.append(f"{k}={sections['Added Associations'][k]}")
    if sections.get("Removed Associations"):
        out.append("")
        out.append("[Removed Associations]")
        for k in sorted(sections["Removed Associations"]):
            out.append(f"{k}={sections['Removed Associations'][k]}")
    mimeapps.parent.mkdir(parents=True, exist_ok=True)
    mimeapps.write_text("\n".join(out) + "\n", encoding="utf-8")

    # If binding to sublime_text.desktop, ensure user override advertises the MIME type
    subl = home / ".local/share/applications/sublime_text.desktop"
    if app == "sublime_text.desktop" and subl.is_file() and not mt.startswith(("x-scheme-handler/", "message/", "chemical/")):
        txt = subl.read_text(encoding="utf-8")
        lines = txt.splitlines()
        for i, line in enumerate(lines):
            if line.startswith("MimeType="):
                mts = [m for m in line.split("=", 1)[1].split(";") if m.strip()]
                if mt not in mts:
                    mts.append(mt)
                    mts.sort()
                    lines[i] = "MimeType=" + ";".join(mts) + ";"
                    subl.write_text("\n".join(lines) + "\n", encoding="utf-8")
                break

    if not args.no_rebuild:
        subprocess.run(["update-desktop-database", str(home / ".local/share/applications")], capture_output=True)
        if shutil.which("kbuildsycoca6"):
            subprocess.run(["kbuildsycoca6", "--noincremental"], capture_output=True)

    new_dft = run_cmd(["xdg-mime", "query", "default", mt])
    print(f"[SET] {mt}: {old} -> {app} (verified xdg-mime default: {new_dft})")
    return 0


def cmd_audit(args: argparse.Namespace) -> int:
    home = Path.home()
    findings: list[dict[str, Any]] = []

    def add_finding(severity: str, category: str, message: str, detail: Any = None) -> None:
        findings.append({"severity": severity, "category": category, "message": message, "detail": detail})

    # 1. Broken Actions= in .desktop files
    broken_actions = []
    for d in [Path("/usr/share/applications"), Path("/usr/local/share/applications"), home / ".local/share/applications"]:
        if not d.is_dir():
            continue
        for p in sorted(d.glob("*.desktop")):
            cp = configparser.RawConfigParser(interpolation=None, strict=False)
            try:
                cp.read(p, encoding="utf-8")
            except Exception:
                continue
            if cp.has_option("Desktop Entry", "Actions"):
                for act in [a.strip() for a in cp.get("Desktop Entry", "Actions").split(";") if a.strip()]:
                    if not cp.has_section(f"Desktop Action {act}"):
                        broken_actions.append(f"{p} (missing Action '{act}')")
    if broken_actions:
        add_finding("HIGH", "desktop", f"{len(broken_actions)} .desktop file(s) reference undefined Actions", broken_actions)

    # 2. Stale userapp-*.desktop stubs & legacy mimeapps.list
    userapps = list((home / ".local/share/applications").glob("userapp-*.desktop"))
    if userapps:
        add_finding("MEDIUM", "desktop", f"{len(userapps)} stale userapp-*.desktop stub(s) in ~/.local/share/applications")
    if (home / ".local/share/applications/mimeapps.list").is_file():
        add_finding("LOW", "mimeapps", "Legacy redundant ~/.local/share/applications/mimeapps.list exists")

    # 3. Dangling .desktop references in ~/.config/mimeapps.list
    mimeapps = home / ".config/mimeapps.list"
    if not mimeapps.is_file():
        add_finding("HIGH", "mimeapps", "~/.config/mimeapps.list does not exist")
    else:
        missing_refs: dict[str, int] = {}
        userapp_refs: list[str] = []
        sec = None
        for line in mimeapps.read_text(encoding="utf-8", errors="ignore").splitlines():
            s = line.strip()
            if s.startswith("[") and s.endswith("]"):
                sec = s[1:-1]
                continue
            if "=" in s and sec in ("Default Applications", "Added Associations"):
                k, v = s.split("=", 1)
                for app in [x.strip() for x in v.split(";") if x.strip()]:
                    if app.startswith("userapp-"):
                        userapp_refs.append(f"{k}={app}")
                    if not find_desktop_file(app, home):
                        missing_refs[app] = missing_refs.get(app, 0) + 1
        if missing_refs:
            add_finding("HIGH", "mimeapps", f"{len(missing_refs)} missing .desktop target(s) in ~/.config/mimeapps.list", missing_refs)
        if userapp_refs:
            add_finding("MEDIUM", "mimeapps", f"{len(userapp_refs)} userapp-* reference(s) in ~/.config/mimeapps.list", userapp_refs[:10])

    # 4. Uncompiled /usr/local/share/mime or missing /etc/xdg/menus/applications.menu
    if (Path("/usr/local/share/mime/packages")).is_dir() and any(Path("/usr/local/share/mime/packages").glob("*.xml")):
        if not Path("/usr/local/share/mime/mime.cache").is_file():
            add_finding("HIGH", "mime", "/usr/local/share/mime/packages has XML files but mime.cache is missing")
    if Path("/etc/xdg/menus/plasma-applications.menu").is_file() and not Path("/etc/xdg/menus/applications.menu").exists():
        add_finding("MEDIUM", "sycoca", "/etc/xdg/menus/applications.menu symlink missing")

    # 5. Live kbuildsycoca6 warning check (isolated XDG_CACHE_HOME so zero orphan caches)
    if shutil.which("kbuildsycoca6"):
        with tempfile.TemporaryDirectory() as td:
            env = os.environ.copy()
            env["XDG_CACHE_HOME"] = td
            r = subprocess.run(["kbuildsycoca6", "--noincremental"], text=True, capture_output=True, env=env)
            warn_lines = [l for l in (r.stdout + "\n" + r.stderr).splitlines() if l.strip() and "kbuildsycoca6 running..." not in l]
            if warn_lines:
                add_finding("HIGH", "sycoca", f"kbuildsycoca6 emitted {len(warn_lines)} warning line(s)", warn_lines[:15])

    # 6. Key URI scheme checks (always verify http/https/mailto; verify other configured schemes in mimeapps.list)
    broken_schemes = []
    schemes_to_check = ["x-scheme-handler/http", "x-scheme-handler/https", "x-scheme-handler/mailto"]
    if mimeapps.is_file():
        sec = None
        for line in mimeapps.read_text(encoding="utf-8", errors="ignore").splitlines():
            s = line.strip()
            if s.startswith("[") and s.endswith("]"):
                sec = s[1:-1]
                continue
            if sec == "Default Applications" and s.startswith("x-scheme-handler/") and "=" in s:
                mt = s.split("=", 1)[0].strip()
                if mt not in schemes_to_check:
                    schemes_to_check.append(mt)
    for mt in schemes_to_check:
        dft = run_cmd(["xdg-mime", "query", "default", mt])
        if not dft:
            broken_schemes.append(f"{mt} -> <NONE>")
        elif not find_desktop_file(dft, home):
            broken_schemes.append(f"{mt} -> {dft} (MISSING)")
    if broken_schemes:
        add_finding("MEDIUM", "schemes", f"{len(broken_schemes)} broken/unmapped core URI scheme(s)", broken_schemes)

    # 7. Stale deleted mime.cache / ksycoca FDs in running KDE processes
    stale_procs: list[str] = []
    uid = os.getuid()
    for pid_dir in Path("/proc").iterdir():
        if not pid_dir.name.isdigit():
            continue
        try:
            if pid_dir.stat().st_uid != uid:
                continue
            comm = (pid_dir / "comm").read_text(encoding="utf-8", errors="ignore").strip()
            if comm not in ("dolphin", "kded6", "xdg-desktop-por", "kactivitymanage", "plasmashell"):
                continue
            stale_files = set()
            for fd in (pid_dir / "fd").iterdir():
                try:
                    target = os.readlink(fd)
                    if "(deleted)" in target and ("mime.cache" in target or "ksycoca" in target):
                        stale_files.add(Path(target.replace(" (deleted)", "")).name)
                except OSError:
                    continue
            if stale_files:
                stale_procs.append(f"{comm}[{pid_dir.name}]: {', '.join(sorted(stale_files))}")
        except OSError:
            continue
    if stale_procs:
        add_finding("INFO", "runtime", f"{len(stale_procs)} running KDE process(es) still hold deleted mime.cache/ksycoca FDs (run 'mrmime reload')", stale_procs)

    # 8. Split D-Bus session check
    xsession = home / ".xsession"
    if xsession.is_file() and "dbus-run-session" in xsession.read_text(encoding="utf-8", errors="ignore"):
        add_finding("INFO", "session", "~/.xsession invokes dbus-run-session (splits Plasma bus from systemd --user; run 'mrmime fix-xsession' to repair)")

    # Output
    actionable = [f for f in findings if f["severity"] in ("HIGH", "MEDIUM")]
    if args.json:
        print(json.dumps({"clean": len(actionable) == 0, "actionable_count": len(actionable), "findings": findings}, indent=2))
        return 1 if actionable else 0

    print(f"MrMIME Audit — {len(findings)} finding(s) ({len(actionable)} actionable)")
    if not findings:
        print("  [PASS] All MIME databases, desktop files, URI schemes, and KDE caches are clean.")
        return 0
    for f in findings:
        print(f"  [{f['severity']:<6s}] ({f['category']}) {f['message']}")
        if f.get("detail"):
            if isinstance(f["detail"], list):
                for item in f["detail"][:10]:
                    print(f"           - {item}")
            elif isinstance(f["detail"], dict):
                for dk, dv in list(f["detail"].items())[:10]:
                    print(f"           - {dk}: {dv}")
    return 1 if actionable else 0


def main() -> int:
    parser = argparse.ArgumentParser(prog="mrmime", description="MrMIME CLI (inspect / set / audit)")
    sub = parser.add_subparsers(dest="cmd", required=True)

    p_ins = sub.add_parser("inspect", help="Inspect MIME detection, glob weights, KDE vs GIO handlers")
    p_ins.add_argument("target", help="File path, extension (.tsx / go.mod), MIME type, or URI (rdp://)")
    p_ins.add_argument("--json", action="store_true", help="Output JSON")
    p_ins.set_defaults(func=cmd_inspect)

    p_set = sub.add_parser("set", help="Set default handler for a file/ext/MIME/URI and rebuild caches")
    p_set.add_argument("target", help="File path, extension, MIME type, or URI")
    p_set.add_argument("app", help="Desktop file or alias (subl, okteta, vlc, gwenview, peazip, ...)")
    p_set.add_argument("--no-rebuild", action="store_true", help="Skip cache rebuild")
    p_set.set_defaults(func=cmd_set)

    p_aud = sub.add_parser("audit", help="Read-only drift & health audit")
    p_aud.add_argument("--json", action="store_true", help="Output JSON")
    p_aud.set_defaults(func=cmd_audit)

    args = parser.parse_args()
    return args.func(args)


if __name__ == "__main__":
    raise SystemExit(main())
