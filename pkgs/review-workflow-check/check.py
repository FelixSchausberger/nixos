#!/usr/bin/env python3
"""Assert the review-pane chords and the /review packet command."""
import re
import sys


def fail(message):
    print("FAIL: " + message, file=sys.stderr)
    sys.exit(1)


def ok(message):
    print("ok: " + message)


def main():
    rex_path, command_path = sys.argv[1:3]
    text = open(rex_path, encoding="utf-8").read()
    command = open(command_path, encoding="utf-8").read()

    binds = {}
    for key, action in re.findall(r'rex\.bind\(\s*"([^"]+)"\s*,\s*"([^"]+)"', text):
        binds.setdefault(key, []).append(action)

    expected = {
        "review_approve": "ctrl+alt+a",
        "review_packet": "ctrl+alt+p",
        "review_followup": "ctrl+alt+f",
    }
    for action, key in expected.items():
        if action not in binds.get(key, []):
            fail("%s is not bound to %s" % (action, key))
        ok("%s is bound to %s" % (action, key))

    for key, actions in binds.items():
        if len(actions) > 1:
            fail("key %r is bound more than once: %s" % (key, ", ".join(actions)))
    ok("no key has two bindings")

    annotate = dict(re.findall(r'(annotate_\w+)\s*=\s*"([^"]+)"', text))
    if annotate.get("annotate_find") != "ctrl+alt+s":
        fail("plannotator annotate_find is %r, not ctrl+alt+s" % annotate.get("annotate_find"))
    ok("plannotator moved Annotate find to ctrl+alt+s")

    for action, key in annotate.items():
        if key in binds:
            fail("plannotator %s key %r collides with %s" % (action, key, ", ".join(binds[key])))
    ok("no plannotator key collides with a review action")

    if 'label = "review-packet-popup"' not in text:
        fail("the packet popup label is missing")
    if re.search(r'label\s*=\s*"review-packet"', text):
        fail("a block still uses the manual review-packet label")
    ok("the packet popup label is unique")

    stat_lines = re.findall(r"jj diff --stat([^\n`]*)", command)
    if not stat_lines:
        fail("the review command has no jj diff --stat line")
    for rest in stat_lines:
        if not rest.lstrip().startswith("-r "):
            fail("jj diff --stat reads %r without -r; jj treats the revset as a fileset" % rest)
    ok("the review command passes its revset with -r")

    print("review workflow check passed")


if __name__ == "__main__":
    main()
