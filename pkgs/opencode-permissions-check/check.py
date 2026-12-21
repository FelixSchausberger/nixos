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
    worker_path, orchestrator_path, config_path = sys.argv[1:4]
    worker = frontmatter(worker_path)["permissions"]
    orchestrator = frontmatter(orchestrator_path)["permissions"]

    expect_rule(worker, "subagent", "*", "deny", "worker")
    expect_rule(worker, "shell", "opencode *", "deny", "worker")
    # Workmux drives seats, so only the orchestrator may run it; the
    # client-side status plugin runs outside the agent permission model.
    expect_rule(worker, "shell", "workmux *", "deny", "worker")
    if any(
        item.get("action") == "shell"
        and item.get("effect") == "allow"
        and "workmux" in (item.get("resource") or "")
        for item in worker
    ):
        fail("worker allows a workmux command")
    ok("worker cannot drive workmux seats")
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

    # Workmux handles worker lifecycles. The worker's shell boundary allows
    # only read-only review-comment listing, so it cannot manage seats, report
    # or wake an orchestrator.
    for item in worker:
        if (
            item.get("action") == "shell"
            and item.get("effect") == "allow"
            and item.get("resource") != "tuicr review comments *"
        ):
            fail("worker allows unexpected shell command %r" % item.get("resource"))
    ok("worker shell allows only tuicr review comments")

    if any(item.get("action") == "subagent" and item.get("effect") == "allow" for item in worker):
        fail("worker still has a subagent allow")
    ok("worker has no subagent allow")

    expect_rule(orchestrator, "edit", "*", "deny", "orchestrator")
    expect_rule(orchestrator, "edit", "~/.local/state/opencode/orchestrator/*", "allow", "orchestrator")
    expect_rule(orchestrator, "execute", "*", "deny", "orchestrator")
    expect_rule(orchestrator, "subagent", "*", "deny", "orchestrator")
    if any(item.get("action") == "subagent" and item.get("effect") == "allow" for item in orchestrator):
        fail("orchestrator still has a subagent allow")
    ok("orchestrator has no subagent allow")
    expect_rule(orchestrator, "shell", "*", "deny", "orchestrator")
    for resource in ("jj log *", "jj status *", "jj diff *", "jj show *", "jj file show *", "jj file list *", "jj file annotate *"):
        expect_rule(orchestrator, "shell", resource, "allow", "orchestrator")
    expect_rule(orchestrator, "shell", "jj file untrack *", "deny", "orchestrator")
    if rule(orchestrator, "shell", "jj file *", "allow"):
        fail("orchestrator still allows the broad jj file *")
    ok("orchestrator removed the broad jj file * allow")
    for resource in (
        "printenv OPENCODE_SESSION_ID",
        "workmux add *",
        "workmux list *",
        "workmux status *",
        "workmux send *",
        "workmux wait *",
        "tuicr review list *",
        "tuicr review comments *",
        "gh pr view *",
        "gh pr checks *",
        "gh pr list *",
    ):
        expect_rule(orchestrator, "shell", resource, "allow", "orchestrator")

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

    # jjpush stays the only landing path: removal keeps the branch, merge,
    # rebase and run have no allow, and a force flag never reaches an allow.
    for resource in (
        "workmux *",
        "workmux merge *",
        "workmux remove *",
        "workmux remove --force *",
        "workmux rebase *",
        "workmux run *",
    ):
        if rule(orchestrator, "shell", resource, "allow"):
            fail("orchestrator allows %r" % resource)
    ok("orchestrator only allows the seat-driving workmux commands")
    expect_command(orchestrator, "workmux remove task --keep-branch", "allow", "orchestrator")
    expect_command(orchestrator, "workmux remove --keep-branch task", "allow", "orchestrator")
    expect_command(orchestrator, "workmux remove task-foo --keep-branch", "allow", "orchestrator")
    for command in (
        "workmux remove task",
        "workmux remove task --force",
        "workmux remove --force task --keep-branch",
        "workmux remove task --keep-branch --force",
        "workmux remove task -f",
        "workmux remove -f task",
        "workmux remove --keep-branch -f task",
        "workmux remove task --keep-branch -f",
        "workmux merge task",
        "workmux rebase task",
        "workmux run task",
    ):
        expect_command(orchestrator, command, "deny", "orchestrator")
    ok("orchestrator removes only with --keep-branch and never forces, merges, rebases or runs")

    # The orchestrator leaves the review surface to the human: it neither opens
    # the removed worker popup nor adds walkthrough comments itself.
    for resource in ("rex do -b * worker_review *", "tuicr review add *"):
        if rule(orchestrator, "shell", resource, "allow"):
            fail("orchestrator still allows %r" % resource)
    ok("orchestrator neither opens nor annotates the review")

    # No shell report wake or idle polling: completion wake comes from the
    # patched workmux status transition, never from an orchestrator allow rule
    # or a sleep loop.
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

    config = json.load(open(config_path, encoding="utf-8"))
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

    print("opencode permissions check passed")


if __name__ == "__main__":
    main()
