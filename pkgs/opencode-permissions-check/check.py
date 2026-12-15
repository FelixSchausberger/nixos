#!/usr/bin/env python3
"""Assert the deployed opencode agent rules and rendered global policy."""
import json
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


def main():
    worker_path, orchestrator_path, config_path = sys.argv[1:4]
    worker = frontmatter(worker_path)["permissions"]
    orchestrator = frontmatter(orchestrator_path)["permissions"]

    expect_rule(worker, "subagent", "*", "deny", "worker")
    expect_rule(worker, "shell", "opencode *", "deny", "worker")
    # workmux drives seats, so only the orchestrator may run it; the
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
    expect_rule(worker, "shell", "jjseat *", "deny", "worker")
    expect_rule(worker, "shell", "jjseat done --mark", "allow", "worker")
    expect_rule(worker, "shell", "jjseat report *", "allow", "worker")
    expect_rule(worker, "shell", "tuicr review comments *", "allow", "worker")

    if rule(worker, "shell", "jjseat done --mark *", "allow"):
        fail("worker still allows a done --mark wildcard")
    ok("worker only allows the bare done --mark")
    for resource in (
        "jjseat tell-orchestrator *",
        "jjseat spawn *",
        "jjseat rm *",
        "jjseat gc *",
        "jjseat open *",
    ):
        if rule(worker, "shell", resource, "allow"):
            fail("worker allows %r" % resource)
    ok("worker cannot wake the orchestrator or manage seats")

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
        "jjseat spawn *",
        "jjseat workers *",
        "jjseat ls *",
        "jjseat session-dir *",
        "jjseat tell *",
        "jjseat wait *",
        "jjseat done --mark *",
        "jjseat block *",
        "workmux add *",
        "workmux list *",
        "workmux status *",
        "workmux send *",
        "workmux wait *",
        "workmux remove --keep-branch *",
        "tuicr review list *",
        "tuicr review comments *",
        "plannotator-tui rex open *--gate*",
        "gh pr view *",
        "gh pr checks *",
        "gh pr list *",
    ):
        expect_rule(orchestrator, "shell", resource, "allow", "orchestrator")

    # jjpush stays the only landing path: a broad workmux allow would also
    # expose merge, rebase, run and force removal.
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

    # The orchestrator leaves the review pane to the human: it neither opens
    # the popup nor adds the walkthrough comments itself.
    for resource in ("rex do -b * worker_review *", "tuicr review add *"):
        if rule(orchestrator, "shell", resource, "allow"):
            fail("orchestrator still allows %r" % resource)
    ok("orchestrator neither opens nor annotates the review")

    # The completion report replaces polling; a wildcard sleep is how the agent
    # would idle instead of waiting for the worker's prompt.
    if rule(orchestrator, "shell", "sleep *", "allow"):
        fail("orchestrator still allows sleep")
    ok("orchestrator cannot sleep")
    # The review actions run outside the agent's permission model; the agent
    # must not wake itself or bypass the human's decision.
    if rule(orchestrator, "shell", "jjseat tell-orchestrator *", "allow"):
        fail("orchestrator can wake itself")
    ok("orchestrator cannot wake itself")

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
