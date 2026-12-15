# AGENTS.md

Repository guidance for AI agents. Cross-project behavior (jjwork-first,
rebuild prevention, rm shim, gh CLI preference) is defined globally in
`~/.config/opencode/AGENTS.md`; this file adds only what is specific to this
repository.

## GitHub purge in flight (support ticket #4956676)

History was rewritten 2026-11-05 with `git filter-repo
--sensitive-data-removal` and force-pushed; GitHub Support is purging the
archived pull refs and cached views (ticket
`help.github.com/ticket/personal/0/4956676`). While the ticket is open:

- No history rewrites or force-pushes of `main`. Normal append pushes stay
  subject to the usual user authorization for deployed changes, and every
  push must pass `prek run --all-files`; the `forbid-corporate-strings`
  blocklist applies permanently, ticket or not.
- A checkout is clean only when `git cat-file -e
  8d1acde80274c8981f9d567a1ec32b32dabc5f00` fails. The jj journal pins every
  pre-rewrite commit through `refs/jj/keep`, and comin's bare clone holds them
  in frozen packs, so `git reflog expire --expire=now --all && git gc
  --prune=now` cleans neither: re-clone `/per/etc/nixos` and
  `/var/lib/comin/repository`. The same source trees survive in the Nix store
  as inputs of old generations until `nix-collect-garbage -d`.
- Work git/SSH configuration lives in a private flake that depends on this
  repository and extends its host configurations; this repository never gains
  an input, URL or path pointing at it. The public tree carries only the two
  inert include lines (`~/.config/git/private.conf`,
  `~/.ssh/config.d/private.conf`).
- The blocklist is `tools/scripts/forbid-corporate-strings.sh`. It scans the
  tree (including `flake.lock`) and commit descriptions, and `jjpush` runs it
  as a blocking gate; `prek run --all-files` and CI run the same script.
- Full incident context (restricted file, user-owned, never echoed into tool
  output): `~/.local/share/ocws/incident-notes.md`.
- Remove this section only after the user reports the ticket closed.

## Repository

Personal NixOS and Home Manager configuration built on flakes and flake-parts.
The deployed fleet is `desktop`, `m920q`, and `hp-probook-wsl`; `surface` is a
full `nixosConfigurations` member built by CI. The opt-in shelf config is
`hp-probook-vmware` under `flake.legacyConfigurations`, and `hosts/portable`
builds the recovery ISO.

Key paths: `modules/system/` and `modules/home/` (modules), `hosts/` (host
configs), `home/profiles/` (Home Manager profiles), `pkgs/` (custom packages),
`apps/` (flake apps), `tests/` (namaka snapshots), `tests-vm/` (VM tests), and
`tools/` (utilities).

The handrail workspace manager is `jjseat` (`pkgs/jj-tools/jjseat.nix`), wired
in `modules/home/tui/jujutsu.nix`. `jjseat-gc` reclaims finished seats daily;
its classifier and the seat lifecycle are covered by the `jj-workspaces`
skill.

## Documentation Policy

Every fact has one authoritative source: project usage in `README.md`, AI
guidance in `AGENTS.md`, operational procedures in the GitHub Wiki, and code
behavior in inline comments.

Do not create new Markdown files beyond these exceptions:

- `README.md` — project entry point and quick reference
- `AGENTS.md` — AI guidance
- `hosts/installer/README.md` and `hosts/installer/ssh_keys/README.md` —
  installation procedure

Tool-owned Markdown is out of scope of this policy: skill files
(`SKILL.md`), agent commands/agents, and `tools/templates/`
documentation. Long-form material does not belong in the repo as
new Markdown files: architectural decisions stay as inline comments;
procedures live in the GitHub Wiki.

Architectural decisions, design rationale, and "why" choices belong as inline
comments at the site they describe, never in separate overview files.

Comments describe the current state, not relative changes: "uses foo for
authentication", never "changed from bar to foo". Explain why, not what.
Documentation, comments, and committed artifacts contain no emojis.

## Workflow

The global rules cover `jjwork` and workspace isolation. Repository specifics:

- The read-only orchestrator runs in the primary checkout; it plans, audits,
  spawns workers and never edits the repository. Every writer works in a
  `jjseat`. A writer session that starts in the primary must stop and ask the
  orchestrator to spawn a worker. Do not create a workspace yourself. Never run
  a second writer in one seat.
- A seat is a `jjseat` workspace under `~/.local/share/jjseat`; the Rex window
  and the OpenCode conversation tabs are views, not the seat. `seat-title`
  prefixes each root session title with its role (`o:` for orchestrators,
  `w:` for workers) and claims the filler workspace once OpenCode reports its
  title. Closing a conversation tab never releases the jj claim or an open PR.
- Run `jjwork` at session start. Keep status to `done | next | needs you`,
  refresh `REVIEW.md` with `/review`, and run `/done` only after the PR is
  merged or the seat is empty. `/done` calls `jjseat done --mark`, which writes
  the local `done/<workspace>` tag and `<base>/<workspace>.done`; it removes
  nothing. Never force, discard or remove a workspace.
- The seat lifecycle is `jjseat new` for a manual worker or `jjseat spawn` for
  orchestrated work, `jjseat open <task>` for an idle seat, `jjseat
  wait`/`go` to park and release, and `jjseat gc` (daily timer) to reclaim
  marked or stale empty/merged seats. `ctrl+alt+t` opens a plain shell in the
  current Rex session. The first live pass is `jjseat gc --dry-run`.
- The TUI shortcut `ctrl+alt+n` opens a new orchestrator conversation in a new
  OpenCode tab in the current TUI, at the primary. It is the only shortcut; a
  worker comes from that orchestrator's `jjseat spawn` (or a manual
  `jjseat new` in a shell). `ctrl+alt+t` opens a plain Rex shell tab.
- Orchestrated workers are spawned with `jjseat spawn` and tracked by
  `<base>/<workspace>.owner`; at most two live workers per orchestrator and four
  per host (`JJSEAT_MAX_PER_ORCHESTRATOR`, `JJSEAT_MAX_WORKERS`). The worker
  session title is `w: <task> · <short orchestrator title>`, while orchestrator
  sessions carry the `o:` prefix; the workspace slug and the
  `metadata.jjseat.task` stay task-only. The Workers command
  (`ctrl+alt+w`) opens the selected worker's session in a popup above the TUI
  on demand. A worker stops before push, the human reviews the seat diff in
  tuicr, and only after the approval does the worker land its own PR through
  `jjpush`; no force, no manual merge.
  The orchestrator verifies the merge and runs `jjseat done --mark <workspace>`.
  A follow-up stays in the same seat and session.
- After a worker report the orchestrator confirms `REVIEW.md` and posts the
  review summary in chat, ending with "review is ready; press ctrl+alt+r". The
  human opens the seat review with `ctrl+alt+r`; the focused pane decides: an
  orchestrator tab opens its own worker's review (one directly, several through
  a picker, none with a toast), the review pane or a worker popup toggles its
  seat, and a different seat's open review is replaced. The chord closes only
  the review it shows. The human reads the packet with `ctrl+alt+p`, comments
  in tuicr and decides from the pane. The orchestrator never starts, focuses
  or drives tuicr and never opens the layer itself. Do not use plannotator's
  git code review in a jjseat.
  The Rex Annotate module is vendored (`pkgs/plannotator-tui/annotate.nix`): the
  pinned generator hands Rex a raw block id in the session position, where only
  a namespaced full block ID resolves, so the shortcut must not be regenerated.
- `jjseat` never touches the primary checkout, legacy workspaces or a
  checkout outside its base. Removal is `jj workspace forget` plus `rip` into
  the shared graveyard; restore with `rip -s` and `rip -u <graveyard path>`.
- Agents run as the owning user and never need `sudo`: deploys happen through
  comin (origin `main`, `switch`) or `jjtest` (testing bookmark,
  `switch-to-configuration test`); rebuild validation commands stay with the
  user.
- `jj workspace add` run from a stale workspace can leave the new working copy at
  jj's root commit; after creating a workspace, check `@-` is `main@origin` and
  run `jj new main@origin` when it is the root.
- Close-out check: before wrapping up a session, re-run any task list the
  session started with and verify every item was addressed - committed,
  pushed, or explicitly deferred with a note. Sessions have repeatedly left
  half-staged work reported as done; this check is the remedy. After the PR
  merges, `/done` marks the seat, the person closes the conversation's OpenCode
  tab (the Rex window stays for its other conversations), and the daily
  `jjseat gc` reclaims it. A top-level conversation is the person's review
  record and is never deleted automatically.
- `jjpush` only pushes changes descended from `main`. If it refuses, run
  `jjwork` first.
- One long-lived branch: `main`. Every other branch is ephemeral and
  auto-created by `jjpush` from the commit description; never push a named
  branch by hand.
- One concern per change and per PR. Squash-merge collapses a PR to one commit,
  so split with `jj split`, fold follow-up fixes with `jj absorb`, and turn
  accidentally-stacked changes into siblings with `jj parallelize`.
- Rebase only with jj. `git rebase`, `git commit --amend`, and `gh stack`
  rebase/sync verbs run a second rebase engine and cause divergent change-ids.
- Deploy WIP with `jjtest`, not a background timer: it points the per-host
  `testing-<hostname>` bookmark at a change for the comin local remote to apply
  with `switch-to-configuration test`. `jjpush` lands changes on `main`.

## Validation

Run before pushing:

```bash
nix fmt                # alejandra, prettier, treefmt
heavy prek run --all-files   # commit hooks (deadnix, statix, ripsecrets, ...)
heavy namaka check     # snapshot tests
heavy nix flake check  # evaluate all configurations
heavy nix eval --json .#packages.x86_64-linux --apply 'ps: builtins.mapAttrs (_: v: v.drvPath) ps' >/dev/null
                       # instantiate all package drvs (flake check is WHNF-only; CI runs this)
```

`heavy` is the one-slot-per-host gate for commands that fork a multi-GB
evaluator: `nix build`, `nix flake check`, the package instantiation eval,
`namaka` and `prek` (it runs namaka). It waits on
`${XDG_RUNTIME_DIR:-/run/user/$UID}/nix-heavy.slot` for `HEAVY_TIMEOUT` seconds
(default 1800) and, on the m920q, runs the command in a `MemoryMax=6G` scope.
`nix fmt`, edits, reads and `jj` stay outside the slot; do not wrap them, and do
not run two heavy commands concurrently by bypassing it. A refused slot exits
75; wait and retry rather than running the command raw. A `heavy` nested inside
a held slot passes straight through, so wrapping a command that already runs
under `heavy` is safe.

`just` wraps common flows (`just niri-validate`, `just fmt`, `just test`,
`just validate`); the recipes require `nix develop`, and `just check`,
`just test` and `just eval-packages` take the heavy slot.

When a change needs a rebuild, test with
`sudo nixos-rebuild test --flake .` and ask the user to apply it permanently.

## Skills

Load the matching skill instead of guessing: `nix-expert` (flake, derivations,
modules, packaging), `nix-testing` (namaka and VM tests), `jj-commit-workflow`
(commit, describe, push), `jj-workspaces` (jjseat seats and isolation).
Defined in this repository: `design-audit` (plan and diff audit,
`.opencode/skills/`), `vitals-triage` (systemd/vitals issues) and `log-triage`
(Loki/Alloy log findings).

## AI Assistant Configuration

Configuration lives in `modules/home/tui/ai-assistants/`:
`behaviors.nix` owns the global behavior definitions, `opencode/shared.nix`
assembles them with the model, permissions, formatters and skills,
`opencode/default.nix` holds the shell integration (`oc`, the GitHub token
export, sops secrets), and `opencode/opencode.nix` renders the config into the
canonical `~/.config/opencode/`. Project skills live in `.opencode/skills/`;
the rest are deployed globally from `ai-assistants/skills/`. Credentials are
database-backed, so `opencode auth login <provider>` is needed once.

Launch OpenCode through the shared wrapper only: it is exposed as `opencode`,
with `opencode-native` as an alias. `nix shell` or an absolute store path
skips it and loses the graveyard wiring; agent tool calls are covered
separately by the `shell` wrapper the config sets, because opencode builds the
tool PATH from the login shell rather than from its own environment.
