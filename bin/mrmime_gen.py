#!/usr/bin/env python3
"""
MrMIME Declarative Profile Generator (Module 2)

Reads profiles/<name>.toml (plus optional overlays like sec-re.toml), inspects
installed .desktop files and compiled MIME databases on the host, and synthesizes:
  - mimeapps.list (zero dangling .desktop references, automatic fallback chains)
  - sublime_text.desktop (only when sublime_text is installed, with all valid text/code MIMEs)
"""

from __future__ import annotations

import argparse
import os
import sys
import tomllib
from pathlib import Path
from typing import Any


def get_desktop_dirs(home: Path) -> list[Path]:
    return [
        home / ".local/share/applications",
        Path("/usr/local/share/applications"),
        Path("/usr/share/applications"),
        home / ".local/share/flatpak/exports/share/applications",
        Path("/var/lib/flatpak/exports/share/applications"),
    ]


def scan_installed_desktops(home: Path) -> set[str]:
    found: set[str] = set()
    for d in get_desktop_dirs(home):
        if d.is_dir():
            for p in d.glob("*.desktop"):
                found.add(p.name)
    return found


def load_mime_db(home: Path) -> tuple[set[str], dict[str, set[str]]]:
    all_types: set[str] = set()
    parents: dict[str, set[str]] = {}
    for mdir in [Path("/usr/share/mime"), Path("/usr/local/share/mime"), home / ".local/share/mime"]:
        tf = mdir / "types"
        if tf.is_file():
            for line in tf.read_text(encoding="utf-8", errors="ignore").splitlines():
                t = line.strip()
                if t:
                    all_types.add(t)
        sf = mdir / "subclasses"
        if sf.is_file():
            for line in sf.read_text(encoding="utf-8", errors="ignore").splitlines():
                parts = line.strip().split()
                if len(parts) == 2:
                    parents.setdefault(parts[0], set()).add(parts[1])
    return all_types, parents


def is_subclass(mt: str, target: str, parents: dict[str, set[str]], visited: set[str] | None = None) -> bool:
    if visited is None:
        visited = set()
    if mt == target:
        return True
    if mt in visited:
        return False
    visited.add(mt)
    for p in parents.get(mt, ()):
        if is_subclass(p, target, parents, visited):
            return True
    return False


def deep_merge(base: dict[str, Any], override: dict[str, Any]) -> dict[str, Any]:
    out = dict(base)
    for k, v in override.items():
        if k in out and isinstance(out[k], dict) and isinstance(v, dict):
            out[k] = deep_merge(out[k], v)
        elif k in out and isinstance(out[k], list) and isinstance(v, list) and k in ("text_exceptions", "extra_editor_mimes"):
            merged = list(out[k])
            for item in v:
                if item not in merged:
                    merged.append(item)
            out[k] = merged
        else:
            out[k] = v
    return out


def load_profile(profiles_dir: Path, name: str, seen: set[str] | None = None) -> dict[str, Any]:
    if seen is None:
        seen = set()
    if name in seen:
        raise ValueError(f"Circular profile inheritance: {name}")
    seen.add(name)
    path = profiles_dir / f"{name}.toml"
    if not path.is_file():
        raise FileNotFoundError(f"Profile not found: {path}")
    data = tomllib.loads(path.read_text(encoding="utf-8"))
    parent_name = data.get("meta", {}).get("extends")
    if parent_name:
        parent = load_profile(profiles_dir, parent_name, seen)
        return deep_merge(parent, data)
    return data


def parse_existing_mimeapps(path: Path) -> dict[str, dict[str, str]]:
    sections: dict[str, dict[str, str]] = {"Default Applications": {}, "Added Associations": {}, "Removed Associations": {}}
    if not path.is_file():
        return sections
    cur: str | None = None
    for raw in path.read_text(encoding="utf-8", errors="ignore").splitlines():
        s = raw.strip()
        if not s or s.startswith("#"):
            continue
        if s.startswith("[") and s.endswith("]"):
            cur = s[1:-1]
            sections.setdefault(cur, {})
            continue
        if "=" in s and cur is not None:
            k, v = s.split("=", 1)
            sections[cur][k.strip()] = v.strip()
    return sections


def resolve_role(role_name: str, roles: dict[str, list[str]], installed: set[str]) -> list[str]:
    candidates = roles.get(role_name, [])
    return [c for c in candidates if c in installed]


def generate_mimeapps(
    profiles_dir: Path,
    profile_name: str,
    overlays: list[str],
    home: Path,
    preserve_path: Path | None = None,
) -> tuple[str, list[str], dict[str, Any]]:
    cfg = load_profile(profiles_dir, profile_name)
    for ov in overlays:
        ov_data = load_profile(profiles_dir, ov)
        cfg = deep_merge(cfg, ov_data)

    installed = scan_installed_desktops(home)
    all_types, parents = load_mime_db(home)

    roles: dict[str, list[str]] = cfg.get("roles", {})
    auto_rules: dict[str, Any] = cfg.get("auto_rules", {})
    mime_roles: dict[str, str] = cfg.get("mime_roles", {})

    defaults: dict[str, str] = {}
    added: dict[str, list[str]] = {}
    removed: dict[str, str] = {}

    # Optionally preserve user-specific existing entries (only valid installed desktops, never userapp-*)
    if preserve_path and preserve_path.is_file():
        existing = parse_existing_mimeapps(preserve_path)
        for k, v in existing.get("Default Applications", {}).items():
            if k == "eapplication/vnd.ms-word":
                continue
            apps = [a.strip() for a in v.split(";") if a.strip() and not a.strip().startswith("userapp-") and a.strip() in installed]
            if apps:
                defaults[k] = apps[0]
        for k, v in existing.get("Added Associations", {}).items():
            if k == "eapplication/vnd.ms-word":
                continue
            apps = [a.strip() for a in v.split(";") if a.strip() and not a.strip().startswith("userapp-") and a.strip() in installed]
            if apps:
                added[k] = apps
        removed = existing.get("Removed Associations", {})

    def assign(mt: str, role_name: str) -> None:
        resolved = resolve_role(role_name, roles, installed)
        if not resolved:
            return
        defaults[mt] = resolved[0]
        cur = [a for a in added.get(mt, []) if a in installed and not a.startswith("userapp-")]
        merged: list[str] = []
        for a in resolved + cur:
            if a not in merged:
                merged.append(a)
        added[mt] = merged

    # 1. Auto-assign text/*, subclasses of text/plain, json, xml, javascript
    text_role = auto_rules.get("text_and_subclasses_role", "editor")
    text_exceptions = set(auto_rules.get("text_exceptions", []))
    office_media_prefixes = (
        "application/vnd.oasis.opendocument.",
        "application/vnd.sun.xml.",
        "application/vnd.openxmlformats-",
        "application/vnd.ms-",
        "image/",
        "audio/",
        "video/",
        "model/",
        "font/",
    )

    for mt in sorted(all_types):
        if mt in text_exceptions or mt.startswith(office_media_prefixes):
            continue
        if (
            mt.startswith("text/")
            or is_subclass(mt, "text/plain", parents)
            or is_subclass(mt, "text/javascript", parents)
            or is_subclass(mt, "application/json", parents)
            or is_subclass(mt, "application/xml", parents)
        ):
            assign(mt, text_role)

    for mt in auto_rules.get("extra_editor_mimes", []):
        if mt not in text_exceptions:
            assign(mt, text_role)

    # 2. Auto-assign audio/*, video/*, image/*
    audio_role = auto_rules.get("audio_role", "audio")
    video_role = auto_rules.get("video_role", "media")
    image_role = auto_rules.get("image_role", "image")
    for mt in sorted(all_types):
        if mt.startswith("audio/"):
            assign(mt, audio_role)
        elif mt.startswith("video/"):
            assign(mt, video_role)
        elif mt.startswith("image/"):
            assign(mt, image_role)

    # 3. Apply explicit mime_roles (highest priority, including overlays like sec-re)
    for mt, role_name in mime_roles.items():
        assign(mt, role_name)

    # Render mimeapps.list
    lines = [
        f"# Generated by MrMIME (profile={profile_name}, overlays={','.join(overlays) or 'none'})",
        "[Default Applications]",
    ]
    for k in sorted(defaults.keys()):
        lines.append(f"{k}={defaults[k]}")
    lines.append("")
    lines.append("[Added Associations]")
    for k in sorted(added.keys()):
        if added[k]:
            lines.append(f"{k}={';'.join(added[k])};")
    if removed:
        lines.append("")
        lines.append("[Removed Associations]")
        for k in sorted(removed.keys()):
            lines.append(f"{k}={removed[k]}")

    subl_mimes = sorted(
        mt for mt, app in defaults.items()
        if app == "sublime_text.desktop"
        and mt in all_types
        and not mt.startswith(("message/", "chemical/"))
    )

    stats = {
        "profile": profile_name,
        "overlays": overlays,
        "installed_desktops": len(installed),
        "known_mimes": len(all_types),
        "defaults_count": len(defaults),
        "added_count": len(added),
        "subl_mimes_count": len(subl_mimes),
        "unresolved_roles": [r for r in roles if not resolve_role(r, roles, installed)],
    }
    return "\n".join(lines) + "\n", subl_mimes, stats


def render_sublime_desktop(subl_mimes: list[str]) -> str:
    return (
        "[Desktop Entry]\n"
        "Version=1.0\n"
        "Type=Application\n"
        "Name=Sublime Text\n"
        "GenericName=Text Editor\n"
        "Comment=Sophisticated text editor for code, markup and prose\n"
        "Exec=/opt/sublime_text/sublime_text %F\n"
        "Terminal=false\n"
        f"MimeType={';'.join(subl_mimes)};\n"
        "Icon=sublime-text\n"
        "Categories=Development;TextEditor;\n"
        "StartupNotify=true\n"
        "Actions=new-window;new-file;\n\n"
        "[Desktop Action new-window]\n"
        "Name=New Window\n"
        "Exec=/opt/sublime_text/sublime_text --launch-or-new-window\n\n"
        "[Desktop Action new-file]\n"
        "Name=New File\n"
        "Exec=/opt/sublime_text/sublime_text --command new_file\n"
    )


def main() -> int:
    parser = argparse.ArgumentParser(description="MrMIME Declarative Profile Generator")
    parser.add_argument("--profiles-dir", type=Path, default=Path(__file__).resolve().parent.parent / "profiles")
    parser.add_argument("--profile", default="kde", help="Base profile name (kde, cosmic, minimal)")
    parser.add_argument("--overlay", action="append", default=[], help="Overlay profile(s), e.g. --overlay sec-re")
    parser.add_argument("--home", type=Path, default=Path.home(), help="Target user home directory")
    parser.add_argument("--preserve", type=Path, default=None, help="Existing mimeapps.list to preserve extra custom schemes from")
    parser.add_argument("--out-mimeapps", type=Path, default=None, help="Output path for mimeapps.list (default: stdout)")
    parser.add_argument("--out-sublime", type=Path, default=None, help="Output path for sublime_text.desktop")
    args = parser.parse_args()

    # Allow comma or '+' shorthand like --profile kde+sec-re
    overlays = list(args.overlay)
    profile = args.profile
    if "+" in profile:
        parts = [p.strip() for p in profile.split("+") if p.strip()]
        profile = parts[0]
        overlays = parts[1:] + overlays

    content, subl_mimes, stats = generate_mimeapps(
        profiles_dir=args.profiles_dir,
        profile_name=profile,
        overlays=overlays,
        home=args.home,
        preserve_path=args.preserve,
    )

    if args.out_mimeapps:
        args.out_mimeapps.parent.mkdir(parents=True, exist_ok=True)
        args.out_mimeapps.write_text(content, encoding="utf-8")
        print(f"[GEN] Wrote {args.out_mimeapps} ({stats['defaults_count']} defaults, {stats['added_count']} added)")
    else:
        sys.stdout.write(content)

    if args.out_sublime and subl_mimes:
        args.out_sublime.parent.mkdir(parents=True, exist_ok=True)
        args.out_sublime.write_text(render_sublime_desktop(subl_mimes), encoding="utf-8")
        print(f"[GEN] Wrote {args.out_sublime} ({stats['subl_mimes_count']} MIME types)")

    if stats["unresolved_roles"]:
        print(f"[GEN] Uninstalled optional roles skipped: {', '.join(stats['unresolved_roles'])}", file=sys.stderr)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
