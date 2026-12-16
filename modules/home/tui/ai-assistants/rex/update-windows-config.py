#!/usr/bin/env python3
"""Patch the managed appearance keys in the Windows Rex client config.ini.

The Windows client stores local UI state in
%LOCALAPPDATA%\\Superlogical\\Rex\\config.ini and marks the file as not intended
for hand-editing. Patch only the managed keys in their own INI scope, preserve
every other line and section, and leave the file untouched when it is already
in the desired state.
"""

import os
import re
import stat
import sys
import tempfile
from pathlib import Path

GLOBAL_KEYS = (
    ("font_family", "FiraCode Nerd Font Mono"),
    ("use_transparent_background", "true"),
    ("use_transparent_terminal_background", "true"),
    ("tint_with_theme", "true"),
    ("theme", "dark"),
    ("dark_theme_color_palette", "glass_dark"),
    ("background_opacity", "0.25"),
)
WIN32_KEYS = (("window_backdrop", "mica"),)
PALETTE_SECTION = "palettes.glass_dark"
PALETTE_KEYS = (
    ("background", "#06070b"),
    ("foreground", "#cdd6f4"),
    ("cursor", "#cba6f7"),
    ("cursor_text", "#06070b"),
    ("terminal_selection_background", "#313244"),
    ("terminal_selection_foreground", "#cdd6f4"),
)

SECTION_RE = re.compile(r"^\s*\[([^\]]*)\]\s*(?:[#;].*)?$")
NOT_SECTION = object()


def split_ending(line):
    if line.endswith("\r\n"):
        return line[:-2], "\r\n"
    if line.endswith("\n"):
        return line[:-1], "\n"
    if line.endswith("\r"):
        return line[:-1], "\r"
    return line, ""


def parse_section(body):
    match = SECTION_RE.match(body)
    if not match:
        return NOT_SECTION
    name = match.group(1).strip()
    return None if name in ("", "*") else name.lower()


def setting_key(body):
    stripped = body.strip()
    if not stripped or stripped.startswith(("#", ";")):
        return None
    if "=" not in stripped:
        return None
    key, _, _ = stripped.partition("=")
    return key.strip()


def scope_of_line(entries):
    """Return the effective scope of every entry, including section headers."""
    scope = None
    result = []
    for body, _ending in entries:
        result.append(scope)
        section = parse_section(body)
        if section is not NOT_SECTION:
            scope = section
    return result


def section_span(entries, scope_name):
    """Return (header index, exclusive end index) of an existing section."""
    for idx, (body, _ending) in enumerate(entries):
        if parse_section(body) == scope_name:
            end = len(entries)
            for after in range(idx + 1, len(entries)):
                if parse_section(entries[after][0]) is not NOT_SECTION:
                    end = after
                    break
            return idx, end
    return None


def update_key(entries, scope_name, key, value, newline):
    scopes = scope_of_line(entries)
    matches = [
        idx
        for idx, (body, _ending) in enumerate(entries)
        if scopes[idx] == scope_name and setting_key(body) == key
    ]
    canonical = (f"{key} = {value}", newline)

    if matches:
        first = matches[0]
        _body, ending = entries[first]
        entries[first] = (canonical[0], ending)
        for idx in reversed(matches[1:]):
            del entries[idx]
        return

    if scope_name is None:
        insert_at = len(entries)
        for idx, (body, _ending) in enumerate(entries):
            if parse_section(body) is not NOT_SECTION:
                insert_at = idx
                break
        while insert_at > 0 and entries[insert_at - 1][0].strip() == "":
            insert_at -= 1
    else:
        span = section_span(entries, scope_name)
        if span is None:
            if entries and entries[-1][1] == "":
                entries[-1] = (entries[-1][0], newline)
            if entries and entries[-1][0].strip() != "":
                entries.append(("", newline))
            entries.append((f"[{scope_name}]", newline))
            entries.append(canonical)
            return
        header_idx, end_idx = span
        # Append after the section's last non-blank line so multiple new keys
        # keep their configured order and existing comments stay attached.
        insert_at = header_idx + 1
        for idx in range(header_idx + 1, end_idx):
            if entries[idx][0].strip() != "":
                insert_at = idx + 1

    if insert_at > 0 and entries[insert_at - 1][1] == "":
        entries[insert_at - 1] = (entries[insert_at - 1][0], newline)
    if insert_at < len(entries) and entries[insert_at][1] == "":
        entries[insert_at] = (entries[insert_at][0], newline)
    entries.insert(insert_at, canonical)


def patch(text):
    entries = [split_ending(line) for line in text.splitlines(keepends=True)]
    newline = next((ending for _body, ending in entries if ending), "\n")

    for key, value in GLOBAL_KEYS:
        update_key(entries, None, key, value, newline)
    for key, value in WIN32_KEYS:
        update_key(entries, "win32", key, value, newline)
    for key, value in PALETTE_KEYS:
        update_key(entries, PALETTE_SECTION, key, value, newline)

    return "".join(body + ending for body, ending in entries)


def main():
    if len(sys.argv) != 2:
        print(f"usage: {sys.argv[0]} CONFIG_INI", file=sys.stderr)
        return 2

    path = Path(sys.argv[1])
    if not path.is_file():
        print(f"rex-windows-config: {path} does not exist", file=sys.stderr)
        return 1

    original = path.read_bytes().decode("utf-8")
    updated = patch(original)
    if updated == original:
        return 0

    mode = stat.S_IMODE(path.stat().st_mode)
    fd, tmp_name = tempfile.mkstemp(
        dir=path.parent, prefix=f".{path.name}.", suffix=".tmp"
    )
    try:
        with os.fdopen(fd, "w", encoding="utf-8", newline="") as handle:
            handle.write(updated)
        os.chmod(tmp_name, mode)
        os.replace(tmp_name, path)
    except BaseException:
        try:
            os.unlink(tmp_name)
        except FileNotFoundError:
            pass
        raise
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
