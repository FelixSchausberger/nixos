#!/usr/bin/env python3
"""Assert the deployed opencode agent rules and rendered global policy."""
import json
import re
import sys

import yaml


def fail(message):
    print("FAIL: " + message, file=sys.stderr)
    sys.exit(1)


def ok(message):
    print("ok: " + message)


def frontmatter(path):
    text = open(path, encoding="utf-8").read()
    if not text.startswith("---\n"):
        fail("%s has no frontmatter" % path)
    end = text.find("\n---\n", 4)
    if end < 0:
        fail("%s has an unterminated frontmatter" % path)
    return yaml.safe_load(text[4:end])


def rule(rules, action, resource, effect):
    return any(
        item.get("action") == action
        and item.get("resource") == resource
        and item.get("effect") == effect
        for item in rules
    )


def expect_rule(rules, action, resource, effect, label):
    if not rule(rules, action, resource, effect):
        fail("%s: missing %s %r %r" % (label, action, resource, effect))
    ok("%s: %s %r %r" % (label, action, resource, effect))


def rule_index(rules, action, resource, effect):
    for index, item in enumerate(rules):
        if (
            item.get("action") == action
            and item.get("resource") == resource
            and item.get("effect") == effect
        ):
            return index
    return -1


def expect_rule_after(rules, action, resource, effect, earlier_action, earlier_resource, earlier_effect, label):
    """Rules resolve by last match, so a narrower rule must follow its broad rule."""
    earlier = rule_index(rules, earlier_action, earlier_resource, earlier_effect)
    later = rule_index(rules, action, resource, effect)
    if earlier < 0:
        fail("%s: missing %s %r %r" % (label, earlier_action, earlier_resource, earlier_effect))
    if later < 0:
        fail("%s: missing %s %r %r" % (label, action, resource, effect))
    if later <= earlier:
        fail(
            "%s: %s %r %r must follow %s %r %r"
            % (label, action, resource, effect, earlier_action, earlier_resource, earlier_effect)
        )
    ok(
        "%s: %s %r %r overrides %s %r %r"
        % (label, action, resource, effect, earlier_action, earlier_resource, earlier_effect)
    )


def wildcard_match(pattern, text):
    regex = "".join(".*" if part == "*" else re.escape(part) for part in re.split(r"(\*)", pattern))
    return re.fullmatch(regex, text) is not None


def shell_effect(rules, command):
    """The effect of the last shell rule matching command, or None."""
    effect = None
    for item in rules:
        if item.get("action") != "shell":
            continue
        resource = item.get("resource") or ""
        if wildcard_match(resource, command):
            effect = item.get("effect")
    return effect


def expect_command(rules, command, effect, label):
    actual = shell_effect(rules, command)
    if actual != effect:
        fail("%s: %r resolves to %r, expected %r" % (label, command, actual, effect))
    ok("%s: %r -> %s" % (label, command, actual))


def main():
    worker_path, orchestrator_path, design_auditor_path, config_path, cli_path = sys.argv[1:6]
    worker_text = open(worker_path, encoding="utf-8").read()
    orchestrator_text = open(orchestrator_path, encoding="utf-8").read()
    design_auditor_text = open(design_auditor_path, encoding="utf-8").read()
    worker_doc = frontmatter(worker_path)
    orchestrator_doc = frontmatter(orchestrator_path)
    design_auditor_doc = frontmatter(design_auditor_path)
    worker = worker_doc["permissions"]
    orchestrator = orchestrator_doc["permissions"]
    design_auditor = design_auditor_doc["permissions"]

    expect_rule(worker, "subagent", "*", "deny", "worker")
    expect_rule(worker, "shell", "opencode *", "deny", "worker")
    # The report bridge allows only the one prompt-queue endpoint on the
    # orchestrator session, after the broad opencode deny so it wins by
    # last-match ordering.
    expect_rule_after(
        worker,
        "shell",
        "opencode api post /api/session/*/prompt *",
        "allow",
        "shell",
        "opencode *",
        "deny",
        "worker",
    )
    expect_command(
        worker,
        "opencode api post /api/session/ses_orchestrator/prompt -d '{\"text\":\"report ready\",\"delivery\":\"queue\"}'",
        "allow",
        "worker",
    )
    expect_command(worker, "opencode run task", "deny", "worker")
    expect_command(worker, "opencode api post /api/session -d '{}'", "deny", "worker")
    # Rookery task/cleanup state belongs to the orchestrator plugin tools, so a
    # worker's shell cannot mutate it.
    expect_rule(worker, "shell", "rookery *", "deny", "worker")
    if any(
        item.get("action") == "shell"
        and item.get("effect") == "allow"
        and "rookery" in (item.get("resource") or "")
        for item in worker
    ):
        fail("worker allows a rookery command")
    ok("worker cannot drive rookery seats")
    expect_rule(worker, "shell", "gh api *", "deny", "worker")
    expect_rule(worker, "shell", "jj workspace *", "deny", "worker")
    expect_rule(worker, "shell", "jj --ignore-working-copy workspace *", "deny", "worker")
    expect_rule(worker, "shell", "jj -R * workspace *", "deny", "worker")
    expect_rule(worker, "shell", "jj --repository * workspace *", "deny", "worker")
    expect_rule(worker, "shell", "jj git push *", "deny", "worker")
    expect_rule(worker, "shell", "jj --ignore-working-copy git push *", "deny", "worker")
    expect_rule(worker, "shell", "jj -R * git push *", "deny", "worker")
    expect_rule(worker, "shell", "jj --repository * git push *", "deny", "worker")
    expect_rule(worker, "shell", "git push *", "deny", "worker")
    expect_rule(worker, "shell", "git -C * push *", "deny", "worker")
    expect_rule(worker, "shell", "tuicr review comments *", "allow", "worker")

    # The worker edits only its worktree: the primary checkout and the
    # orchestrator state stay read-only to it.
    expect_rule(worker, "edit", "/per/etc/nixos/*", "deny", "worker")
    expect_rule(worker, "edit", "~/.local/state/opencode/orchestrator/*", "deny", "worker")

    # Rookery handles worker lifecycles. The worker's shell boundary allows
    # only read-only review-comment listing and the one prompt-queue endpoint
    # for reports, so it cannot manage seats or reach other opencode commands.
    allowed_worker_shell = {
        "tuicr review comments *",
        "opencode api post /api/session/*/prompt *",
    }
    for resource in sorted(allowed_worker_shell):
        expect_rule(worker, "shell", resource, "allow", "worker")
    for item in worker:
        if (
            item.get("action") == "shell"
            and item.get("effect") == "allow"
            and item.get("resource") not in allowed_worker_shell
        ):
            fail("worker allows unexpected shell command %r" % item.get("resource"))
    ok("worker shell allows only tuicr review comments and the orchestrator prompt queue")

    if any(item.get("action") == "subagent" and item.get("effect") == "allow" for item in worker):
        fail("worker still has a subagent allow")
    ok("worker has no subagent allow")

    expect_rule(orchestrator, "edit", "*", "deny", "orchestrator")
    expect_rule(orchestrator, "edit", "~/.local/state/opencode/orchestrator/*", "allow", "orchestrator")
    expect_rule(orchestrator, "execute", "*", "deny", "orchestrator")
    expect_rule(orchestrator, "subagent", "*", "deny", "orchestrator")
    expect_rule_after(
        orchestrator,
        "subagent",
        "design-auditor",
        "allow",
        "subagent",
        "*",
        "deny",
        "orchestrator",
    )
    for item in orchestrator:
        if (
            item.get("action") == "subagent"
            and item.get("effect") == "allow"
            and item.get("resource") != "design-auditor"
        ):
            fail("orchestrator allows unexpected subagent %r" % item.get("resource"))
    ok("orchestrator allows only the design-auditor subagent")
    expect_rule(orchestrator, "shell", "*", "deny", "orchestrator")
    for resource in ("jj log *", "jj status *", "jj diff *", "jj show *", "jj file show *", "jj file list *", "jj file annotate *"):
        expect_rule(orchestrator, "shell", resource, "allow", "orchestrator")
    expect_rule(orchestrator, "shell", "jj file untrack *", "deny", "orchestrator")
    if rule(orchestrator, "shell", "jj file *", "allow"):
        fail("orchestrator still allows the broad jj file *")
    ok("orchestrator removed the broad jj file * allow")
    orchestrator_shell_allows = {
        "jj log *",
        "jj status *",
        "jj diff *",
        "jj show *",
        "jj file show *",
        "jj file list *",
        "jj file annotate *",
        "jj bookmark list *",
        "jj git fetch *",
        "printenv OPENCODE_SESSION_ID",
        "rookery review *",
        "rookery ls",
        "rookery ls *",
        "rookery why *",
        "tuicr review list *",
        "tuicr review comments *",
        "gh pr view *",
        "gh pr checks *",
        "gh pr list *",
    }
    for resource in sorted(orchestrator_shell_allows):
        expect_rule(orchestrator, "shell", resource, "allow", "orchestrator")
    for item in orchestrator:
        if (
            item.get("action") == "shell"
            and item.get("effect") == "allow"
            and item.get("resource") not in orchestrator_shell_allows
        ):
            fail("orchestrator allows unexpected shell command %r" % item.get("resource"))
    ok("orchestrator shell allows only read-only jj, Rookery inspection, review and PR commands")
    expect_command(orchestrator, "rookery review task", "allow", "orchestrator")
    expect_command(orchestrator, "rookery ls --json", "allow", "orchestrator")
    expect_command(orchestrator, "rookery ls", "allow", "orchestrator")
    expect_command(orchestrator, "rookery why task", "allow", "orchestrator")
    for command in (
        "rookery create task",
        "rookery task add test",
        "rookery task done task",
        "rookery task fact task --pr url --pr-state merged",
        "rookery clean --apply",
        "rookery done task",
        "rookery rm --force task",
        "rookery gc",
        "rookery reap --roots",
        "rookery_delegate",
        "jj-tidy",
        "jj-tidy --help",
        "jj-tidy && rookery ls --json",
    ):
        expect_command(orchestrator, command, "deny", "orchestrator")
    ok("orchestrator cannot run mutating Rookery commands or jj-tidy")

    # The plan gate is opened by the human's Rex shortcut; the orchestrator
    # never launches plannotator itself.
    if any(
        item.get("action") == "shell"
        and item.get("effect") == "allow"
        and "plannotator" in (item.get("resource") or "")
        for item in orchestrator
    ):
        fail("orchestrator allows a plannotator command")
    ok("orchestrator cannot launch plannotator itself")

    # Cleanup goes through the Rookery plugin tool, never a force flag or a
    # broad shell allow.
    for resource in ("rookery *", "rookery create *", "rookery clean *", "rookery done *", "rookery rm *"):
        if rule(orchestrator, "shell", resource, "allow"):
            fail("orchestrator allows %r" % resource)
    ok("orchestrator only allows read-only Rookery shell commands")

    # The orchestrator leaves the review surface to the human: it neither opens
    # the removed worker popup nor adds walkthrough comments itself.
    for resource in ("rex do -b * worker_review *", "tuicr review add *"):
        if rule(orchestrator, "shell", resource, "allow"):
            fail("orchestrator still allows %r" % resource)
    ok("orchestrator neither opens nor annotates the review")

    # No shell report wake or idle polling: the worker's queued report prompt
    # is the handoff, never an orchestrator allow rule or a sleep loop.
    # The design auditor is a read-only subagent that runs only the
    # design-audit skill and read-only jj inspection; it cannot edit, execute,
    # spawn children or widen its shell surface.
    if design_auditor_doc.get("mode") != "subagent":
        fail("design-auditor mode is %r, expected subagent" % design_auditor_doc.get("mode"))
    if design_auditor_doc.get("model") != orchestrator_doc.get("model"):
        fail(
            "design-auditor model %r differs from orchestrator %r"
            % (design_auditor_doc.get("model"), orchestrator_doc.get("model"))
        )
    ok("design-auditor is a subagent on the orchestrator model")
    expect_rule(design_auditor, "edit", "*", "deny", "design-auditor")
    expect_rule(design_auditor, "execute", "*", "deny", "design-auditor")
    expect_rule(design_auditor, "subagent", "*", "deny", "design-auditor")
    if any(item.get("action") == "subagent" and item.get("effect") == "allow" for item in design_auditor):
        fail("design-auditor has a subagent allow")
    ok("design-auditor cannot edit, execute or spawn subagents")
    expect_rule(design_auditor, "skill", "*", "deny", "design-auditor")
    expect_rule_after(
        design_auditor,
        "skill",
        "design-audit",
        "allow",
        "skill",
        "*",
        "deny",
        "design-auditor",
    )
    for item in design_auditor:
        if (
            item.get("action") == "skill"
            and item.get("effect") == "allow"
            and item.get("resource") != "design-audit"
        ):
            fail("design-auditor allows unexpected skill %r" % item.get("resource"))
    ok("design-auditor allows only the design-audit skill")
    expect_rule(design_auditor, "shell", "*", "deny", "design-auditor")
    design_auditor_shell_allows = {
        "jj log *",
        "jj status *",
        "jj diff *",
        "jj show *",
        "jj file show *",
        "jj file list *",
        "jj file annotate *",
        "jj help *",
    }
    for resource in sorted(design_auditor_shell_allows):
        expect_rule(design_auditor, "shell", resource, "allow", "design-auditor")
    for item in design_auditor:
        if (
            item.get("action") == "shell"
            and item.get("effect") == "allow"
            and item.get("resource") not in design_auditor_shell_allows
        ):
            fail("design-auditor allows unexpected shell command %r" % item.get("resource"))
    expect_command(design_auditor, "jj diff -r @-", "allow", "design-auditor")
    expect_command(design_auditor, "jj file show README.md", "allow", "design-auditor")
    expect_command(design_auditor, "jj help diff", "allow", "design-auditor")
    expect_command(design_auditor, "jj file untrack README.md", "deny", "design-auditor")
    expect_command(design_auditor, "jj git fetch", "deny", "design-auditor")
    expect_command(design_auditor, "git status", "deny", "design-auditor")
    ok("design-auditor shell allows only read-only jj inspection and help")
    if rule(orchestrator, "shell", "sleep *", "allow"):
        fail("orchestrator still allows sleep")
    ok("orchestrator cannot sleep")
    for item in orchestrator:
        if (
            item.get("action") == "shell"
            and item.get("effect") == "allow"
            and "tell-orchestrator" in (item.get("resource") or "")
        ):
            fail("orchestrator can wake itself")
    ok("orchestrator cannot wake itself from shell")

    config_text = open(config_path, encoding="utf-8").read()
    cli_text = open(cli_path, encoding="utf-8").read()
    config = json.loads(config_text)
    if config.get("default_agent") != "orchestrator":
        fail("default_agent is not orchestrator")
    ok("default_agent is orchestrator")
    global_rules = config.get("permissions", [])
    for action, resource, effect in (
        ("shell", "git reset*", "deny"),
        ("shell", "git push *", "deny"),
        ("shell", "nixos-rebuild *switch*", "deny"),
        ("shell", "deploy*", "deny"),
        ("shell", "sops *", "deny"),
        ("edit", "*", "allow"),
        ("edit", "/per/etc/nixos/*", "deny"),
    ):
        expect_rule(global_rules, action, resource, effect, "global")

    plugins = config.get("plugins", [])
    if len(plugins) != 4:
        fail("expected four server plugins, found %d" % len(plugins))
    rookery_plugins = [
        item
        for item in plugins
        if isinstance(item, dict) and "/bin/rookery" in str((item.get("options") or {}).get("rookery", ""))
    ]
    if len(rookery_plugins) != 1:
        fail("expected exactly one Rookery plugin entry with its binary path")
    rookery_plugin = rookery_plugins[0]
    rookery_package = str(rookery_plugin.get("package", ""))
    if "/nix/store/" not in rookery_package or "rookery-opencode" not in rookery_package:
        fail("Rookery plugin package is not the pinned rookery-opencode store path: %r" % rookery_package)
    rookery_bin = rookery_plugin["options"]["rookery"]
    if not (rookery_bin.startswith("/nix/store/") and rookery_bin.endswith("/bin/rookery")):
        fail("Rookery plugin binary path is not absolute: %r" % rookery_bin)
    ok("server plugins include the Rookery plugin with its absolute binary path")
    workflow_plugins = [
        item
        for item in plugins
        if isinstance(item, dict) and "/bin/jj" in str((item.get("options") or {}).get("jj", ""))
    ]
    if len(workflow_plugins) != 1:
        fail("expected the fleet workflow plugin with its jj binary path")
    ok("server plugins keep the fleet workflow plugin")

    cli = json.loads(cli_text)
    cli_plugins = cli.get("plugins", [])
    if len(cli_plugins) != 1 or any(
        not (isinstance(path, str) and path.startswith("/nix/store/")) for path in cli_plugins
    ):
        fail("cli.json plugins must be the single immutable rex-seat store path")
    if "rex-seat" not in cli_plugins[0]:
        fail("cli.json does not point at the rex-seat pane-claim bridge")
    ok("cli.json loads only the immutable rex-seat pane-claim bridge")

    for label, text in (
        ("worker", worker_text),
        ("orchestrator", orchestrator_text),
        ("design-auditor", design_auditor_text),
        ("opencode config", config_text),
        ("cli config", cli_text),
    ):
        if "workmux" in text.lower():
            fail("%s still references workmux" % label)
        if "rookery_board" in text or "rookery-tui" in text:
            fail("%s references the Rookery board/TUI" % label)
    ok("agents and rendered OpenCode config carry no workmux or Rookery board references")

    print("opencode permissions check passed")


if __name__ == "__main__":
    main()
