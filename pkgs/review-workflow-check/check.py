#!/usr/bin/env python3
"""Assert the review-pane chords, the /review command and the human-driven flow."""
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

    if 'placement = "popup"' not in text:
        fail("init.lua does not keep Annotate on popup placement")
    ok("Annotate opens in a popup, backed by the usrbinenv wrapper")

    # ctrl+alt+r resolves the focused pane from its program-resume record, never
    # from a remembered last review: an orchestrator tab opens its own worker
    # (one directly, several through the picker, none with the explanatory
    # toast), and a seat pane (the review itself, a worker popup) uses its own
    # seat.
    if "review_dir_state" in text:
        fail("the Rex config still keeps last-review module state")
    ok("no last-review module state")

    focused = lua_function(text, "focused_session")
    if focused is None or "program_resume_records" not in focused:
        fail("focused_session does not read the block's program-resume record")
    if "(ses_[%w_]+)" not in focused:
        fail("focused_session does not match an OpenCode session id")
    active = lua_function(text, "active_root")
    if active is None or "focused_session(" not in active:
        fail("active_root does not reuse focused_session")
    if '"session-dir"' not in active:
        fail("active_root does not resolve the session directory")
    ok("focused_session reads the program-resume record and active_root reuses it")

    base_fn = lua_function(text, "seat_base")
    if base_fn is None:
        fail("seat_base is missing")
    if "rex.exec.session" not in base_fn:
        fail("seat_base does not resolve the jjseat base on the session host")
    if "os.getenv" in base_fn:
        fail("seat_base still reads the client environment")
    if "JJSEAT_BASE" in base_fn:
        fail("seat_base still reads JJSEAT_BASE")
    if "${XDG_DATA_HOME:-$HOME/.local/share}/jjseat" not in base_fn:
        fail("seat_base does not query the documented jjseat base default")
    if "timeout = 5" not in base_fn:
        fail("seat_base does not bound the session-host query")
    ok("seat_base resolves the jjseat base on the session host")

    if re.search(r"rex\.exec\s*\(", text):
        fail("init.lua still calls bare rex.exec; review work must use rex.exec.session")
    if re.search(r'rex\.exec\(\s*\{\s*"jjseat"', text):
        fail("the review path still runs jjseat on the client")
    if "rex.json.decode" in text:
        fail("init.lua still decodes jjseat JSON")
    ok("the review path runs session-host work through rex.exec.session")

    worker_lines_fn = lua_function(text, "worker_lines")
    if worker_lines_fn is None:
        fail("worker_lines is missing")
    if "rex.exec.session" not in worker_lines_fn:
        fail("worker_lines does not run jjseat on the session host")
    for token in ('"workers"', '"--short"', '"--orchestrator"'):
        if token not in worker_lines_fn:
            fail("worker_lines does not call jjseat workers with %s" % token)
    ok("worker_lines parses the terminal-safe listing on the session host")

    workers_fn = lua_function(text, "orchestrator_workers")
    if workers_fn is None:
        fail("orchestrator_workers is missing")
    if "worker_lines(" not in workers_fn:
        fail("orchestrator_workers does not reuse worker_lines")
    if "--json" in workers_fn or "rex.exec(" in workers_fn:
        fail("orchestrator_workers does not delegate to the shared parser")
    ok("orchestrator_workers reuses the session-host worker listing")

    picker = lua_function(text, "pick_orchestrator_worker")
    if picker is None or "rex.ui.pick" not in picker:
        fail("pick_orchestrator_worker does not open rex.ui.pick")
    if "items = workers" not in picker:
        fail("pick_orchestrator_worker does not use the parsed worker rows")
    if "worker.pr" in text or "worker.task" in text:
        fail("the orchestrator picker still depends on JSON-only fields")
    ok("the orchestrator picker uses workspace, state and outcome rows")

    # Floating-layer toggles survive a program rewriting the block label (the
    # terminal title): the label scan is cheap and keeps older layers closing,
    # while the live foreground process and block cwd identify the layer when
    # the label changed. CLI-invoked toggles (worker popup) start with fresh
    # config state, so module state cannot be the mechanism.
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

    toggle_fn = lua_function(text, "toggle_worker_review")
    if toggle_fn is None:
        fail("toggle_worker_review is missing")
    if 'find_floating_layer("worker-review"' not in toggle_fn:
        fail("toggle_worker_review does not find the open worker-review layer by label or process")
    if '"tuicr"' not in toggle_fn or "seat_at(dir) ~= nil" not in toggle_fn:
        fail("toggle_worker_review does not identify a tuicr layer in a seat")
    same = toggle_fn.find("open_dir == seat_dir")
    close = toggle_fn.find("close_floating(layer)")
    replace = toggle_fn.find("open_worker_review(ctx, seat_dir)")
    if same < 0 or close < 0 or replace < 0:
        fail("toggle_worker_review does not close the same seat and replace another")
    if not (same < close < replace):
        fail("toggle_worker_review closes an open review before comparing its seat")
    ok("the worker review toggles only for its own seat and replaces another")

    start = text.find('name = "review_task"')
    if start < 0:
        fail("review_task is missing")
    end = text.find("rex.action{", start)
    block = text[start:] if end < 0 else text[start:end]
    for needle, message in (
        ("active_root(ctx)", "review_task does not resolve the focused block"),
        ("seat_at(root)", "review_task does not use a focused seat pane's own seat"),
        ("focused_session(ctx)", "review_task does not read the focused block's session"),
        ("orchestrator_workers(sid)", "review_task does not list the orchestrator's workers"),
        ("#workers == 0", "review_task does not handle zero workers"),
        ("#workers > 1", "review_task does not handle several workers"),
        ("workers[1]", "review_task does not open a single worker directly"),
        ("pick_orchestrator_worker(workers)", "review_task does not pick among several workers"),
        ("worker.id", "review_task does not resolve the selected worker row"),
        ("toggle_worker_review(ctx, seat_dir)", "review_task does not toggle the resolved seat"),
    ):
        if needle not in block:
            fail(message)
    if '"No workers to review for this orchestrator"' not in block:
        fail("review_task lacks the no-workers toast")
    if "review_dir_state" in block:
        fail("review_task still uses last-review state")
    toggle_pos = block.find("toggle_worker_review(ctx, seat_dir)")
    manual_pos = block.find('find_floating_layer("review-diff", { "tuicr" }')
    opening_pos = block.find("new_layer")
    if toggle_pos < 0 or manual_pos < 0 or opening_pos < 0:
        fail("review_task is missing the seat toggle, the manual layer or its open call")
    if not toggle_pos < manual_pos < opening_pos:
        fail("review_task resolves and toggles the seat before the manual review layer")
    if "seat_at(dir) == nil" not in block:
        fail("review_task does not identify the manual tuicr layer outside a seat")
    if "pick_worker()" not in block:
        fail("review_task lost the primary worker-picker fallback")
    ok("review_task resolves the orchestrator tab's worker before any manual layer")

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

    if 'label = "review-packet-popup"' not in text:
        fail("the packet popup label is missing")
    if re.search(r'label\s*=\s*"review-packet"', text):
        fail("a block still uses the manual review-packet label")
    ok("the packet popup label is unique")

    # Each toggle surface identifies its layer by live process and directory,
    # not only by the label the terminal title can overwrite.
    packet_start = text.find('name = "review_packet"')
    if packet_start < 0:
        fail("review_packet is missing")
    packet_end = text.find("rex.action{", packet_start)
    packet_block = text[packet_start:] if packet_end < 0 else text[packet_start:packet_end]
    if "find_floating_process(" not in packet_block or '"rdxt"' not in packet_block:
        fail("review_packet does not find the open packet by its rdxt process")
    if "cwd == dir" not in packet_block:
        fail("review_packet does not match the rdxt process in the packet directory")
    popup_start = text.find('name = "worker_popup"')
    if popup_start < 0:
        fail("worker_popup is missing")
    popup_end = text.find("rex.action{", popup_start)
    popup_block = text[popup_start:] if popup_end < 0 else text[popup_start:popup_end]
    if "find_floating_layer(" not in popup_block:
        fail("worker_popup does not find an open popup by process identity")
    for program in ('"opencode"', '"opencode-native"'):
        if program not in popup_block:
            fail("worker_popup does not match %s" % program)
    if "cwd == dir" not in popup_block:
        fail("worker_popup does not match the opencode process in the seat directory")
    jj_start = text.find('name = "jj_overview"')
    if jj_start < 0:
        fail("jj_overview is missing")
    jj_end = text.find("rex.action{", jj_start)
    jj_block = text[jj_start:] if jj_end < 0 else text[jj_start:jj_end]
    if 'find_floating_layer("jjui", { "jjui" }' not in jj_block:
        fail("jj_overview does not identify the open layer by its jjui process")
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
