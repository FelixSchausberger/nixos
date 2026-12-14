#!/usr/bin/env python3
"""Assert the review-pane chords, the /review command and the human-driven flow."""
import re
import sys


def fail(message):
    print("FAIL: " + message, file=sys.stderr)
    sys.exit(1)


def ok(message):
    print("ok: " + message)


def main():
    rex_path, command_path, orchestrator_path, annotate_path = sys.argv[1:5]
    text = open(rex_path, encoding="utf-8").read()
    command = open(command_path, encoding="utf-8").read()
    orchestrator = open(orchestrator_path, encoding="utf-8").read()
    annotate_module = open(annotate_path, encoding="utf-8").read()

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
    if "review_task" not in binds.get("ctrl+alt+r", []):
        fail("ctrl+alt+r is not bound to review_task")
    ok("ctrl+alt+r stays on review_task")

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

    start = text.find('name = "review_task"')
    if start < 0:
        fail("review_task is missing")
    end = text.find("rex.action{", start)
    block = text[start:] if end < 0 else text[start:end]
    toggle = block.find('find_floating("worker-review")')
    manual = block.find('find_floating("review-diff")')
    opening = block.find("new_layer")
    if toggle < 0:
        fail("review_task does not close an open worker review")
    if manual >= 0 and manual < toggle:
        fail("review_task checks the manual layer before the worker review")
    if opening >= 0 and opening < toggle:
        fail("review_task opens a layer before it toggles the worker review")
    ok("review_task closes the worker review before opening")

    if "rex do" in orchestrator:
        fail("the orchestrator prompt still mentions rex do")
    if "worker_review" in orchestrator:
        fail("the orchestrator prompt still mentions worker_review")
    if re.search(r'resource:\s*"[^"]*worker_review[^"]*"', orchestrator):
        fail("the orchestrator permissions still allow worker_review")
    if re.search(r'resource:\s*"tuicr review add \*"', orchestrator):
        fail("the orchestrator can still add review comments")
    for resource in ("tuicr review list *", "tuicr review comments *"):
        if not re.search(r'resource:\s*"%s"' % re.escape(resource), orchestrator):
            fail("the orchestrator lost the %r rule" % resource)
    if "press ctrl+alt+r" not in orchestrator:
        fail("the orchestrator prompt does not point the human at ctrl+alt+r")
    ok("the orchestrator leaves the review pane to the human")

    # The Annotate module is vendored because upstream 0.21.1 forwards the raw
    # pane block into Rex's session position. Assert the deployed module keeps
    # the namespaced block, drops the redundant session, and carries the pinned
    # binary, and that init.lua still loads modules from ~/.config/rex.
    if 'if not block:find(":", 1, true) then block = "block:" .. block end' not in annotate_module:
        fail("the vendored Annotate module lost the block: normalization")
    if 'argv[#argv + 1] = "--session"' in annotate_module:
        fail("the vendored Annotate module still forwards --session")
    if "@BIN@" in annotate_module:
        fail("the vendored Annotate module kept the binary placeholder")
    if "/bin/plannotator-tui" not in annotate_module:
        fail("the vendored Annotate module does not name plannotator-tui")
    if 'package.path = home .. "/.config/rex/?.lua;" .. package.path' not in text:
        fail("init.lua does not load the modules under ~/.config/rex")
    ok("the vendored Annotate module normalizes the block target")

    if 'label = "review-packet-popup"' not in text:
        fail("the packet popup label is missing")
    if re.search(r'label\s*=\s*"review-packet"', text):
        fail("a block still uses the manual review-packet label")
    ok("the packet popup label is unique")

    env = re.search(r"local seat_env = \{(.*?)\n\}", text, re.S)
    if env is None:
        fail("seat_env is missing")
    body = env.group(1)
    if re.search(r"=\s*false", body):
        fail("seat_env passes false, which Rex exports as the literal string")
    for name in ("JJSEAT_BASE", "OPENCODE_DB"):
        if not re.search(r'%s\s*=\s*""' % name, body):
            fail("seat_env does not neutralize %s with an empty value" % name)
    ok("seat_env neutralizes the test overrides with empty values")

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
