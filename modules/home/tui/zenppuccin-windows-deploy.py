#!/usr/bin/env python3
"""Deploy the Zenppuccin theme into Windows Zen Browser profiles from WSL.

Usage: zenppuccin-windows-deploy.py STAGE_DIR ZEN_ROOT

STAGE_DIR holds the Nix-staged theme files (theme/<relative>), the two CSS
import lines (userChrome.import, userContent.import) and the user_pref()
lines (user.prefs.js). ZEN_ROOT is %AppData%\\zen; its profiles.ini is the
only profile registry. Every Path= entry is resolved (honouring IsRelative)
and only existing directories are touched.

The theme files are written as real copies rather than symlinks because
about: pages run sandboxed and cannot follow symlinks out of the profile.
userChrome.css and userContent.css get the import prepended once while
preserving existing CSS, user.js gets a marker-delimited managed block, and
prefs.js is never written. The helper exits successfully without touching
anything when profiles.ini is absent.
"""

import os
import re
import shutil
import sys
import tempfile
from pathlib import Path

BEGIN_MARKER = "// BEGIN zenppuccin managed block (NixOS)"
END_MARKER = "// END zenppuccin managed block (NixOS)"
CSS_MARKER = "/* zenppuccin managed import (NixOS) */"


def read_text(path):
    return path.read_bytes().decode("utf-8", errors="surrogateescape")


def write_bytes_atomic(path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp_name = tempfile.mkstemp(dir=path.parent, prefix=f".{path.name}.", suffix=".tmp")
    try:
        with os.fdopen(fd, "wb") as handle:
            handle.write(data)
        try:
            os.chmod(tmp_name, 0o644)
        except OSError:
            pass
        os.replace(tmp_name, path)
    except BaseException:
        try:
            os.unlink(tmp_name)
        except FileNotFoundError:
            pass
        raise


def parse_profiles_ini(text):
    sections = []
    current = None
    for raw in text.splitlines():
        line = raw.strip()
        if not line or line.startswith(("#", ";")):
            continue
        if line.startswith("[") and line.endswith("]"):
            current = {}
            sections.append(current)
            continue
        if current is None or "=" not in line:
            continue
        key, value = line.split("=", 1)
        current[key.strip().lower()] = value.strip()
    return sections


def windows_path_to_wsl(raw_path, zen_root):
    match = re.match(r"^([A-Za-z]):/(.*)$", raw_path)
    if not match:
        return None
    if len(zen_root.parts) >= 3 and zen_root.parts[1] == "mnt":
        mount = Path(zen_root.parts[0], zen_root.parts[1], zen_root.parts[2])
        return mount.joinpath(match.group(2))
    return None


def discover_profiles(zen_root):
    ini = zen_root / "profiles.ini"
    if not ini.is_file():
        return []
    text = ini.read_bytes().decode("utf-8", errors="replace")
    profiles = []
    seen = set()
    for entry in parse_profiles_ini(text):
        raw_path = entry.get("path", "").strip()
        if not raw_path:
            continue
        raw_path = raw_path.replace("\\", "/")
        is_relative = entry.get("isrelative", "1").strip().lower() != "0"
        if is_relative:
            candidate = zen_root / raw_path
        else:
            converted = windows_path_to_wsl(raw_path, zen_root)
            candidate = converted if converted is not None else Path(raw_path)
        if not candidate.is_dir():
            continue
        resolved = candidate.resolve()
        if resolved in seen:
            continue
        seen.add(resolved)
        profiles.append(resolved)
    return profiles


def seed_theme(stage_theme, profile):
    src_files = {}
    for dirpath, _dirnames, filenames in os.walk(stage_theme):
        for name in filenames:
            full = Path(dirpath) / name
            rel = full.relative_to(stage_theme).as_posix()
            src_files[rel] = full
    if not src_files:
        raise ValueError(f"no theme files found under {stage_theme}")

    dest_root = profile / "chrome" / "zenppuccin"
    dest_root.mkdir(parents=True, exist_ok=True)

    expected_dirs = {"."}
    for rel in src_files:
        parent = Path(rel).parent
        while str(parent) != ".":
            expected_dirs.add(parent.as_posix())
            parent = parent.parent

    # Remove files (and symlinked directories) the pinned theme no longer
    # ships so the profile copy tracks STAGE_DIR/theme exactly.
    for dirpath, dirnames, filenames in os.walk(dest_root, topdown=False, followlinks=False):
        current = Path(dirpath)
        for name in filenames:
            full = current / name
            rel = full.relative_to(dest_root).as_posix()
            if rel not in src_files:
                full.unlink()
        for name in dirnames:
            full = current / name
            rel = full.relative_to(dest_root).as_posix()
            if full.is_symlink():
                full.unlink()
            elif rel not in expected_dirs:
                shutil.rmtree(full)

    for rel, src in sorted(src_files.items()):
        dest = dest_root / rel
        data = src.read_bytes()
        if dest.is_symlink() or not dest.is_file() or dest.read_bytes() != data:
            write_bytes_atomic(dest, data)


def ensure_import(profile, css_name, import_line):
    css_path = profile / "chrome" / css_name
    existing = ""
    if css_path.exists() or css_path.is_symlink():
        existing = read_text(css_path)
    if import_line in existing:
        return
    newline = "\r\n" if "\r\n" in existing else "\n"
    block = f"{CSS_MARKER}{newline}{import_line}{newline}"
    updated = block + newline + existing if existing else block
    if updated != existing:
        write_bytes_atomic(css_path, updated.encode("utf-8", errors="surrogateescape"))


def merge_user_js(profile, pref_lines):
    user_js = profile / "user.js"
    existing = ""
    if user_js.exists() or user_js.is_symlink():
        existing = read_text(user_js)
    newline = "\r\n" if "\r\n" in existing else "\n"
    prefs = [line.strip() for line in pref_lines.splitlines() if line.strip()]
    block = newline.join([BEGIN_MARKER, *prefs, END_MARKER]) + newline

    lines = existing.splitlines(keepends=True)
    output = []
    inserted = False
    index = 0
    while index < len(lines):
        if lines[index].strip() == BEGIN_MARKER:
            end = index + 1
            while end < len(lines) and lines[end].strip() != END_MARKER:
                end += 1
            index = len(lines) if end >= len(lines) else end + 1
            if not inserted:
                output.append(block)
                inserted = True
            continue
        output.append(lines[index])
        index += 1

    if not inserted:
        if output and not output[-1].endswith(("\n", "\r")):
            output[-1] += newline
        output.append(block)

    updated = "".join(output)
    if updated != existing:
        write_bytes_atomic(user_js, updated.encode("utf-8", errors="surrogateescape"))


def deploy_profile(profile, stage, import_lines, pref_lines):
    sine_copy = profile / "chrome" / "sine-mods" / "zenppuccin"
    if sine_copy.exists() or sine_copy.is_symlink():
        print(
            f"zenppuccin-windows: {profile}: chrome/sine-mods/zenppuccin already exists; "
            "leaving it in place",
            file=sys.stderr,
        )
    seed_theme(stage / "theme", profile)
    ensure_import(profile, "userChrome.css", import_lines["userChrome"])
    ensure_import(profile, "userContent.css", import_lines["userContent"])
    merge_user_js(profile, pref_lines)


def main(argv):
    if len(argv) != 3:
        print(f"usage: {argv[0]} STAGE_DIR ZEN_ROOT", file=sys.stderr)
        return 2
    stage = Path(argv[1])
    zen_root = Path(argv[2])

    required = [
        stage / "theme",
        stage / "userChrome.import",
        stage / "userContent.import",
        stage / "user.prefs.js",
    ]
    missing = [str(path) for path in required if not path.exists()]
    if missing:
        print(f"zenppuccin-windows: missing staged input: {', '.join(missing)}", file=sys.stderr)
        return 1

    # Import lines are single-line strings staged by Nix; strip only the
    # trailing newline so the helper can embed them as written.
    import_lines = {
        "userChrome": read_text(stage / "userChrome.import").strip(),
        "userContent": read_text(stage / "userContent.import").strip(),
    }
    pref_lines = read_text(stage / "user.prefs.js")

    for profile in discover_profiles(zen_root):
        try:
            deploy_profile(profile, stage, import_lines, pref_lines)
        except OSError as exc:
            print(f"zenppuccin-windows: {profile}: {exc}", file=sys.stderr)
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
