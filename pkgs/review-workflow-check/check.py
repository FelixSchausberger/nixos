#!/usr/bin/env python3
"""Assert plan gate wiring, workmux dashboard toggle, Rex bindings, Annotate wiring and orchestrator workflow."""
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

    binds = {}
    for key, action in re.findall(r'rex\.bind\(\s*"([^"]+)"\s*,\s*"([^"]+)"', text):
        binds.setdefault(key, []).append(action)

    for key, actions in binds.items():
        if len(actions) > 1:
            fail("key %r is bound more than once: %s" % (key, ", ".join(actions)))
    ok("no key has two bindings")

    for key in ("ctrl+d", "cmd+d"):
        if binds.get(key) != ["pane.send_key"]:
            fail("init.lua does not bind %s once to pane.send_key" % key)
        if re.search(r'rex\.unbind\(\s*"%s"' % re.escape(key), text):
            fail("init.lua unbinds %r; an unbind warns where the key has no default" % key)
        if not re.search(
            r'rex\.bind\(\s*"%s"\s*,\s*"pane\.send_key"\s*,\s*\{\s*key\s*=\s*"ctrl\+d"\s*\}\)'
            % re.escape(key),
            text,
        ):
            fail("init.lua does not send Ctrl+D to the focused terminal for %s" % key)
    ok("Ctrl+D and Cmd+D send Ctrl+D to the focused TUI without unbinding unbound keys")

    for token in ("--block", "PLANNOTATOR_TUI_REX_BLOCK"):
        if token in text:
            fail("init.lua still uses block delivery %r" % token)
    ok("plan review does not use block delivery")

    if binds.get("ctrl+alt+p") != ["plan_review"]:
        fail("ctrl+alt+p is not bound once to plan_review")
    ok("ctrl+alt+p opens plan_review")
    for key, action in (
        ("ctrl+alt+j", "jj_overview"),
        ("ctrl+alt+k", "show_keys"),
        ("ctrl+alt+w", "workmux_dashboard"),
        ("ctrl+alt+t", "client.tab.new"),
    ):
        if action not in binds.get(key, []):
            fail("%s is not bound to %s" % (key, action))
        ok("%s is bound to %s" % (key, action))

    for name in ("jj_overview", "show_keys", "plan_review", "workmux_dashboard"):
        if 'name = "%s"' % name not in text:
            fail("%s action is missing" % name)
    ok("generic, dashboard and plan-review Rex actions survive")

    annotate = dict(re.findall(r'(annotate_\w+)\s*=\s*"([^"]+)"', text))
    if annotate:
        fail("plannotator annotate keys are still overridden: %s" % ", ".join(sorted(annotate)))
    if not re.search(r'plannotator\.setup\{[^}]*keys\s*=\s*false', text):
        fail("plannotator setup does not disable direct keys with keys = false")
    for key in ("ctrl+alt+g", "ctrl+alt+s"):
        if key in binds:
            fail("freed Annotate chord %s is still bound" % key)
    ok("plannotator binds no direct keys and keeps its actions in the palette")

    # plan_review resolves the focused OpenCode session from the block's
    # program-resume record, derives the orchestrator's per-session plan path
    # on the session host, opens plannotator's Rex pane gate with a result file
    # in a floating layer, and queues the decision only to that session.
    plan_session_fn = lua_function(text, "plan_session")
    if plan_session_fn is None:
        fail("plan_session is missing")
    for token in (
        "program_resume_records",
        '"--session"',
        "ses_[A-Za-z0-9]",
        "rex.exec.session",
        "head -1",
    ):
        if token not in plan_session_fn:
            fail("plan_session is missing %s" % token)
    ok("plan_session reads the focused block's OpenCode session record")

    plan_start = text.find('name = "plan_review"')
    if plan_start < 0:
        fail("plan_review is missing")
    plan_end = text.find("rex.action{", plan_start)
    plan_block = text[plan_start:] if plan_end < 0 else text[plan_start:plan_end]
    for token in (
        'find_floating("plan-review")',
        "close_floating(open)",
        "plan_session(ctx)",
        "XDG_STATE_HOME:-$HOME/.local/state",
        "/opencode/orchestrator/",
        "plan.md",
        'test", "-d"',
        "No plan directory at ",
        "find \"$1\" -mindepth 1 -maxdepth 1 -type f -name '*.md'",
        "LC_ALL=C sort",
        "No Markdown plans in ",
        'name == "plan.md"',
        "#docs == 0",
        "#docs == 1",
        "rex.ui.pick{",
        "default plan",
        "items = items",
        "choice == nil",
        "doc.path == choice",
        'sub(1, 1) ~= "/"',
        'mktemp -d "${TMPDIR:-/tmp}/plan-review.XXXXXX"',
        "trap",
        'plannotator-tui rex pane open "$plan" --gate --result-file "$result"',
        "jq -r '.decision // empty'",
        "jq -r '.feedback // empty'",
        "approved",
        "annotated",
        "The human approved $plan.",
        "The human approved $plan with notes:",
        "The human reviewed $plan with notes:",
        "jq -n --arg text",
        'delivery: "queue"',
        "opencode api post",
        '"/api/session/$session/prompt"',
        'label = "plan-review"',
    ):
        if token not in plan_block:
            fail("plan_review is missing %r" % token)
    if "on_completion" in plan_block:
        fail("plan_review sets on_completion; the layer must close when the review finishes")
    for token in ("--block", "PLANNOTATOR_TUI_REX_BLOCK", "--paste"):
        if token in plan_block:
            fail("plan_review uses block/paste delivery %r" % token)
    if "folder" in plan_block.lower():
        fail("plan_review offers a folder review row")
    for token in ("find_floating_layer", "find_floating_process"):
        if token in plan_block:
            fail("plan_review toggles by process instead of the plan-review label")
    ok("plan_review toggles by label, picks a session document and posts to that session")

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

    # The workmux dashboard shortcut toggles the dashboard in a floating layer
    # over the focused pane's working directory, passes the focused block as
    # REX_BLOCK so the workmux wrapper selects the Rex backend, finds workmux
    # on the login shell's session-host PATH, and closes the layer when the
    # dashboard quits (default exit behavior, no on_completion override).
    dash_start = text.find('name = "workmux_dashboard"')
    if dash_start < 0:
        fail("workmux_dashboard is missing")
    dash_end = text.find("rex.action{", dash_start)
    dash_block = text[dash_start:] if dash_end < 0 else text[dash_start:dash_end]
    for token in (
        'find_floating_layer("workmux-dashboard", { "workmux" }',
        "close_floating(open)",
        "focused_root(ctx)",
        'error(err or "No working directory in the focused pane", 0)',
        "rex.session.new_layer",
        "rex.layout.block",
        "flavor = shell",
        'label = "workmux-dashboard"',
        "cwd = root",
        '"env"',
        '"REX_BLOCK=" .. ctx.block_id',
        '"workmux"',
        '"dashboard"',
    ):
        if token not in dash_block:
            fail("workmux_dashboard is missing %r" % token)
    if "on_completion" in dash_block:
        fail("workmux_dashboard sets on_completion; the layer must close when the dashboard quits")
    if "jjseat" in dash_block:
        fail("workmux_dashboard still depends on jjseat")
    ok("ctrl+alt+w toggles workmux dashboard over the focused pane with REX_BLOCK")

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

    # The orchestrator prompt describes the workmux workflow and leaves review
    # to the human.
    for token in (
        "press ctrl+alt+r",
        "review is ready",
        "rex do",
        "worker_review",
        "/done",
        "plannotator-tui rex open",
        "--placement popup --gate",
        "--block",
    ):
        if token in orchestrator:
            fail("the orchestrator prompt still mentions %r" % token)
    if re.search(r'resource:\s*"[^"]*worker_review[^"]*"', orchestrator):
        fail("the orchestrator permissions still allow worker_review")
    if re.search(r'resource:\s*"[^"]*plannotator[^"]*"', orchestrator):
        fail("the orchestrator permissions still allow plannotator")
    if re.search(r'resource:\s*"tuicr review add \*"', orchestrator):
        fail("the orchestrator can still add review comments")
    for token in (
        "workmux spawn",
        "workmux send",
        "workmux remove",
        "--keep-branch",
        "jj-tidy",
        "workmux sidebar",
        "dashboard",
        "ctrl+alt+w",
        "Worktrees view",
        "on demand",
        "pane-backed",
        "workmux wait",
        "completion prompt",
        "printenv OPENCODE_SESSION_ID",
        "~/.local/state/opencode/orchestrator/<session-id>/plan.md",
        "Plan is ready and awaiting review; press ctrl+alt+p.",
        "Additional review Markdown documents may be written beside `plan.md`",
        "picker when other `.md` files exist.",
        "press ctrl+alt+p again.",
        "naming the reviewed file path",
        "Do not use plannotator's git code review.",
        "design-auditor",
        "Orchestrator session: <OPENCODE_SESSION_ID>",
        "report prompt",
        "poll or sleep",
        "wait for",
    ):
        if token not in orchestrator:
            fail("the orchestrator prompt lost %r" % token)
    if "workmux add" in orchestrator:
        fail("the orchestrator prompt still uses workmux add instead of workmux spawn")
    ok("the orchestrator prompt describes the workmux workflow and shortcut plan gate")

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
