#!/usr/bin/env python3
"""Assert the retired review chords stay gone and the workflow contract holds."""
import re
import sys


def fail(message):
    print("FAIL: " + message, file=sys.stderr)
    sys.exit(1)


def ok(message):
    print("ok: " + message)


def lua_function(text, name):
    """The source of a top-level `local function name(...) ... end` block."""
    marker = "local function %s(" % name
    start = text.find(marker)
    if start < 0:
        return None
    stop = text.find("\nend\n", start)
    if stop < 0:
        return None
    return text[start : stop + len("\nend\n")]


def main():
    rex_path, command_path, orchestrator_path, annotate_path, rex_module_path = sys.argv[1:6]
    text = open(rex_path, encoding="utf-8").read()
    command = open(command_path, encoding="utf-8").read()
    orchestrator = open(orchestrator_path, encoding="utf-8").read()
    annotate_module = open(annotate_path, encoding="utf-8").read()
    rex_module = open(rex_module_path, encoding="utf-8").read()

    # The jjseat review surface and worker popup are retired with the seat
    # plugins. Assert the removal from the Rex config, so a stale helper or
    # chord cannot come back unnoticed.
    if "jjseat" in text.lower():
        fail("init.lua still mentions jjseat")
    ok("init.lua has no jjseat reference")

    for token in (
        "review_task",
        "review_packet",
        "review_approve",
        "review_followup",
        "worker_popup",
        "worker_review",
        "seat_base",
        "seat_at",
        "seat_env",
        "review_seat",
        "packet_dir",
        "worker_lines",
        "orchestrator_workers",
        "pick_orchestrator_worker",
        "pick_worker",
        "wake_orchestrator",
        "active_review",
        "toggle_worker_review",
        "open_worker_review",
        "review_list_script",
        "review_comments_script",
        "review_comment_counts",
        "focused_session",
        "active_root",
        "session-dir",
        "owner marker",
    ):
        if token in text:
            fail("init.lua still contains retired symbol %r" % token)
    ok("init.lua dropped the jjseat review actions, helpers and popup")

    binds = {}
    for key, action in re.findall(r'rex\.bind\(\s*"([^"]+)"\s*,\s*"([^"]+)"', text):
        binds.setdefault(key, []).append(action)

    for key, actions in binds.items():
        if len(actions) > 1:
            fail("key %r is bound more than once: %s" % (key, ", ".join(actions)))
    ok("no key has two bindings")

    for key in ("ctrl+alt+r", "ctrl+alt+p", "ctrl+alt+a", "ctrl+alt+f", "ctrl+alt+w"):
        if key in binds:
            fail("stale review/worker chord %r is still bound" % key)
    ok("no stale review or worker-popup chords remain")

    for key, action in (
        ("ctrl+alt+j", "jj_overview"),
        ("ctrl+alt+k", "show_keys"),
        ("ctrl+alt+t", "client.tab.new"),
    ):
        if action not in binds.get(key, []):
            fail("%s is not bound to %s" % (key, action))
        ok("%s is bound to %s" % (key, action))

    for name in ("jj_overview", "show_keys"):
        if 'name = "%s"' % name not in text:
            fail("%s action is missing" % name)
    ok("generic Rex actions survive")

    annotate = dict(re.findall(r'(annotate_\w+)\s*=\s*"([^"]+)"', text))
    if annotate.get("annotate_gate") != "ctrl+alt+g":
        fail("plannotator annotate_gate is %r, not ctrl+alt+g" % annotate.get("annotate_gate"))
    if annotate.get("annotate_find") != "ctrl+alt+s":
        fail("plannotator annotate_find is %r, not ctrl+alt+s" % annotate.get("annotate_find"))
    ok("plannotator annotate keys are intact")

    for action, key in annotate.items():
        if key in binds:
            fail("plannotator %s key %r collides with %s" % (action, key, ", ".join(binds[key])))
    ok("no plannotator key collides with a Rex binding")

    if 'placement = "popup"' not in text:
        fail("init.lua does not keep Annotate on popup placement")
    ok("Annotate opens in a popup, backed by the usrbinenv wrapper")

    # Floating-layer toggles survive a program rewriting the block label (the
    # terminal title): the label scan is cheap and keeps older layers closing,
    # while the live foreground process and block cwd identify the layer when
    # the label changed.
    floating_fn = lua_function(text, "floating_blocks")
    if floating_fn is None or "rex.session.view{}" not in floating_fn:
        fail("floating_blocks does not read rex.session.view")
    if 'layer.kind == "floating"' not in floating_fn or "layer.blocks" not in floating_fn:
        fail("floating_blocks does not walk floating layers' blocks")
    process_fn = lua_function(text, "block_process")
    if process_fn is None:
        fail("block_process is missing")
    if "rex.block.call" not in process_fn or '"process"' not in process_fn:
        fail("block_process does not call the terminal process method")
    if "{ block_id = block_id }" not in process_fn:
        fail("block_process does not pass the block id")
    is_fn = lua_function(text, "process_is")
    if is_fn is None:
        fail("process_is is missing")
    for token in ("proc.name", "proc.argv0"):
        if token not in is_fn:
            fail("process_is does not inspect %s" % token)
    find_process_fn = lua_function(text, "find_floating_process")
    if find_process_fn is None:
        fail("find_floating_process is missing")
    for token in ("floating_blocks()", "block_process(", "process_cwd(", "process_is(proc, programs)", "dir_ok(cwd)"):
        if token not in find_process_fn:
            fail("find_floating_process is missing %s" % token)
    find_label_fn = lua_function(text, "find_floating")
    if find_label_fn is None or "block.label == label" not in find_label_fn:
        fail("the label scan fallback is missing")
    find_layer_fn = lua_function(text, "find_floating_layer")
    if find_layer_fn is None:
        fail("find_floating_layer is missing")
    if "find_floating(label)" not in find_layer_fn or "find_floating_process(programs, dir_ok)" not in find_layer_fn:
        fail("find_floating_layer does not keep the label scan and process fallback")
    ok("floating layers keep the label scan and fall back to live process identity")

    jj_start = text.find('name = "jj_overview"')
    if jj_start < 0:
        fail("jj_overview is missing")
    jj_end = text.find("rex.action{", jj_start)
    jj_block = text[jj_start:] if jj_end < 0 else text[jj_start:jj_end]
    if 'find_floating_layer("jjui", { "jjui" }' not in jj_block:
        fail("jj_overview does not identify the open layer by its jjui process")
    if "focused_root(ctx)" not in jj_block:
        fail("jj_overview does not resolve the focused block's working directory")
    keys_start = text.find('name = "show_keys"')
    if keys_start < 0:
        fail("show_keys is missing")
    keys_end = text.find("rex.action{", keys_start)
    keys_block = text[keys_start:] if keys_end < 0 else text[keys_start:keys_end]
    if 'find_floating_layer("keymap"' not in keys_block:
        fail("show_keys does not identify the open layer by its pager/shell process")
    for program in ('"less"', '"sh"'):
        if program not in keys_block:
            fail("show_keys does not match %s for the keymap layer" % program)
    ok("every floating toggle identifies its layer by live process and cwd")

    # The Annotate module is vendored because upstream 0.21.1 forwards the raw
    # pane block into Rex's session position. Assert the deployed module keeps
    # the namespaced block, drops the redundant session, runs on the session
    # host with a local fallback, and carries the pinned binary; and that
    # init.lua resolves the module directory without HOME.
    if 'if not block:find(":", 1, true) then block = "block:" .. block end' not in annotate_module:
        fail("the vendored Annotate module lost the block: normalization")
    if 'argv[#argv + 1] = "--session"' in annotate_module:
        fail("the vendored Annotate module still forwards --session")
    if "@BIN@" in annotate_module:
        fail("the vendored Annotate module kept the binary placeholder")
    if "/bin/plannotator-tui" not in annotate_module:
        fail("the vendored Annotate module does not name plannotator-tui")
    if "rex.exec.session(argv" not in annotate_module:
        fail("the vendored Annotate module does not launch on the session host")
    if "rex.exec(argv" not in annotate_module:
        fail("the vendored Annotate module lost the local client fallback")
    if '"--block"' not in annotate_module or '"--placement"' not in annotate_module:
        fail("the vendored Annotate module lost its block or placement arguments")
    if 'debug.getinfo(1, "S")' not in text:
        fail("init.lua does not resolve its own directory for the Windows client")
    if 'home .. "/.config/rex/?.lua;"' not in text:
        fail("init.lua does not load modules from ~/.config/rex")
    if 'config_dir .. "/?.lua;"' not in text:
        fail("init.lua does not put its own directory on package.path")
    ok("the vendored Annotate module normalizes the block target and launches on the session host")

    # The Windows client's bundled server reads its copied init.lua with no
    # HOME; the activation must copy the vendored Annotate module beside it.
    if "windows-plannotator-annotate.lua" not in rex_module:
        fail("the Windows Rex deploy does not stage the Annotate module")
    if not re.search(r'windows-plannotator-annotate\.lua"\.source\s*=\s*annotateModule', rex_module):
        fail("the staged Windows Annotate module is not the vendored module")
    if "$target/plannotator/annotate.lua" not in rex_module:
        fail("the Windows activation does not copy plannotator/annotate.lua beside init.lua")
    if "$target/init.lua" not in rex_module:
        fail("the Windows activation lost the init.lua copy")
    ok("the Windows activation deploys init.lua and the Annotate module together")

    # The orchestrator prompt describes the workmux workflow, never the retired
    # jjseat review surface.
    for token in ("jjseat", "press ctrl+alt+r", "ctrl+alt+r", "review is ready", "rex do", "worker_review", "/done"):
        if token in orchestrator:
            fail("the orchestrator prompt still mentions %r" % token)
    if re.search(r'resource:\s*"[^"]*worker_review[^"]*"', orchestrator):
        fail("the orchestrator permissions still allow worker_review")
    if re.search(r'resource:\s*"tuicr review add \*"', orchestrator):
        fail("the orchestrator can still add review comments")
    for token in (
        "workmux add",
        "workmux send",
        "workmux remove",
        "--keep-branch",
        "jj-tidy",
        "workmux sidebar",
        "dashboard",
        "OPENCODE_SESSION_ID",
        "rex-seat",
        "--placement popup --gate",
    ):
        if token not in orchestrator:
            fail("the orchestrator prompt lost %r" % token)
    ok("the orchestrator prompt describes the workmux workflow and gate")

    stat_lines = re.findall(r"jj diff --stat([^\n`]*)", command)
    if not stat_lines:
        fail("the review command has no jj diff --stat line")
    for rest in stat_lines:
        if not rest.lstrip().startswith("-r "):
            fail("jj diff --stat reads %r without -r; jj treats the revset as a fileset" % rest)
    if "REVIEW.md" not in command or "worktree root" not in command:
        fail("the review command does not write REVIEW.md in the worktree root")
    ok("the review command passes its revset with -r and writes REVIEW.md in the worktree root")

    print("review workflow check passed")


if __name__ == "__main__":
    main()
