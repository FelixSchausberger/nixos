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
- The blocklist is `tools/scripts/forbid-corporate-strings.sh`. It scans tree
  contents and paths (including `flake.lock`), and `jjpush` additionally scans
  commit descriptions, author and committer names and emails, and the pushed
  bookmark name as a blocking gate; `prek run --all-files` and CI run the same
  script over the tree.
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

The handrail seat manager is `workmux` (`modules/home/tui/ai-assistants/workmux.nix`),
with the generic `rex-seat` pane-claim bridge, patched `workmux-status`
plugin, server workflow plugin
(`modules/home/tui/ai-assistants/opencode/workflow-plugin/`) and
completion-wake helper in `modules/home/tui/ai-assistants/opencode/` and
`pkgs/workmux-completion-wake/`. The seat lifecycle is covered by the
`workmux-seats` skill.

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
  dispatches workmux workers and never edits the repository. The only jj
  mutation it runs is the post-merge `jj-tidy` cleanup after a verified merge
  and seat removal. During the plan gate it may dispatch only the read-only
  `design-auditor` subagent; workers never spawn subagents. Every writer works
  in its own workmux worktree/seat. A writer session that starts in the
  primary must stop and ask the orchestrator to create a workmux seat. Do not
  create a workspace or worktree yourself. Never run a second writer in one
  worktree.
- A seat is a workmux handle with a jj workspace and bookmark under
  `worktree_dir: ~/.local/share/wmseat/{project}`; a background seat has no
  Rex window at spawn, and the optional Rex window (opened on demand from the
  dashboard Worktrees view, with the `native-worker` agent pane plus a shell
  pane) and OpenCode conversation tabs are views, not the seat. Closing a tab
  or window never releases the jj workspace or an open PR. One writer per
  worktree.
- The human opens the primary OpenCode TUI and starts a fresh orchestrator
  session with `+ New session` (or another new session started in the primary;
  `ctrl+alt+t` opens a plain Rex shell in the current session). Orchestrator
  sessions belong in the primary: a `+` in a worker window is not a way to
  start an orchestrator, and the server workflow plugin refuses an orchestrator
  outside the primary canonical directory. The first prompt is admitted only
  after the plugin verifies the primary checkout is a clean jj working copy and
  refreshes it onto `main@origin`; `/sessions` titles carry `o:` for
  orchestrators and `w:` for workers. The orchestrator writes the brief under
  `~/.local/state/opencode/orchestrator/<task>-<epoch>/` and creates the seat
  with `workmux spawn <task> --base main@origin --prompt-file <brief>`. The
  wrapper provisions the headless jj workspace and handle bookmark with the
  patched workmux `add --headless --json`, creates the worker session on the
  shared OpenCode server with the worker agent, `title` set to the handle and
  `metadata.workmux` owner/handle, and queues the brief; no Rex window or shell
  split opens at spawn. The `post_create` hook moves the bookmark onto the seat
  working copy so `jjpush` publishes the handle as the PR head; `jj-tidy` keeps
  active workmux seat bookmarks and `jjpush` restores a missing handle bookmark
  and records the pushed PR head in existing workmux worktree metadata
  (`workmux.worktree.<handle>.pr-head`); the report lives outside the
  orchestrator state directory (for example
  `~/.local/state/opencode/workers/<task>.md`) because the worker may not edit
  that directory, and the brief carries `Orchestrator session:
  <OPENCODE_SESSION_ID>` as the prompt-queue target for the worker's report.
  Machine state is `workmux list --json` and `workmux status --json`; do not
  poll or sleep.
  Plan review is human-opened: the orchestrator audits the plan with the
  read-only `design-auditor` subagent (inline `design-audit` fallback), writes
  `~/.local/state/opencode/orchestrator/<session-id>/plan.md` and announces
  it; `ctrl+alt+p` opens `plan.md` (or offers a picker for other `.md` files
  beside it) and queues the decision to that session.
- Run `jjwork` at session start. The worker implements within the brief,
  validates with `nix fmt` and the heavy checks through the host's single slot,
  refreshes `REVIEW.md` with `/review` in the worktree root, writes the report,
  and stops before push with status `next` - human review. It queues one
  concise prompt to the orchestrator session id from the brief
  (`opencode api post /api/session/<orchestrator-id>/prompt` with `delivery:
  "queue"`) when the report is ready, when blocked (`needs you`) and after
  landing with the merged PR URL; no polling or repeated messages. Keep status
  to `done | next | needs you`. Heavy checks are `heavy prek run --all-files`,
  `heavy namaka check`, `heavy nix flake check` and the package instantiation
  eval; slot refusals exit 75 and wait/retry. A pane-backed workmux seat's
  status transition to done queues one completion prompt from the captured
  owning orchestrator session id through the shared server prompt API naming
  the seat and worktree; background workers have no pane or status row and
  report only through their queued report prompt. Missing or invalid owner ids,
  a stopped server or a gone session leave status tracking untouched, and one
  done transition queues at most one prompt.
- The human monitors with `workmux sidebar`, `workmux dashboard` and
  `workmux status`; the sidebar orchestrator tile carries `{workers}`, the
  live count of active worker sessions whose `metadata.workmux.owner` matches
  the current orchestrator root. In Rex, `ctrl+alt+w` toggles the workmux
  dashboard in a floating layer over the focused pane's working directory, and
  the layer closes when the dashboard quits. The dashboard Worktrees view lists
  seats and Enter opens a worker window on demand (the configured agent pane
  plus shell split). The human reviews the diff in an opened worker window's shell
  pane with tuicr or the dashboard diff, reads `REVIEW.md` and the report, and
  conveys the decision in chat. The worker's queued report prompt wakes the
  orchestrator (the workmux completion prompt remains for pane-backed seats
  only), which reads the report and `REVIEW.md`, posts the review summary and
  waits for the human's decision without polling. The completion wake is only
  a queued prompt to the owning orchestrator naming the worker seat and
  worktree, not a review decision. Plain `workmux send <handle> <message>`
  queues on the background worker session when one matches the seat worktree
  and metadata handle, otherwise it passes through to the patched workmux; the
  other workmux send forms stay pane-backed. `workmux wait` applies to
  pane-backed agents only. The orchestrator never starts, focuses or drives
  tuicr; there are no review chords, and `ctrl+alt+w` only opens the monitoring
  dashboard.
- On approval the orchestrator relays
  `workmux send <handle> "the human approved; land it"`. The worker runs
  `heavy prek run --all-files`, `jjpush` (PR + auto-merge), watches
  `gh pr checks`, fixes mechanical or CI-only failures, updates its report with
  the PR URL and merged state, queues one prompt with the merged PR URL, and
  stops. Behavior changes return to the human for re-review; no force, no
  manual merge, no second writer. A follow-up stays in the same handle and
  worktree.
- The orchestrator verifies the merge with `gh pr view`/`gh pr checks`, then
  runs `workmux remove <handle> --keep-branch` from the primary and `jj-tidy`.
  The fail-closed `pre_remove` policy (`wmseat-policy pre-remove`) queries the
  handle, the PR head recorded in workmux worktree metadata, and local
  bookmarks on the worktree working-copy commit `@`, and allows removal only
  when every PR found is `MERGED`; unknown, unreadable or `gh` failures refuse.
  `jj-tidy` keeps active workmux seat bookmarks until `workmux remove` clears
  the metadata, so the merged seat checkout still satisfies the jj cleanup
  check without manual bookmark recreation. A scratch or manual seat with no
  PR at all uses
  `WMSEAT_ALLOW_REMOVE=1 workmux remove <handle>` only on an empty PR list;
  OPEN, CLOSED and unknown stay refused. `workmux merge` stays disabled by the
  `pre_merge` hook. The W1 `post_quarantine` hook moves the worktree trash into
  the shared RIP graveyard; restore with `rip -s` and `rip -u <graveyard path>`.
- `rex-seat` is the minimal generic Rex pane-claim bridge the workmux wrapper
  reads; `workmux-status` reports pane status and the orchestrator's
  working-worker count.
  Do not use plannotator's git code review. The Rex Annotate module is vendored
  (`pkgs/plannotator-tui/annotate.nix`): the pinned generator hands Rex a raw
  block id in the session position, where only a namespaced full block ID
  resolves, so the shortcut must not be regenerated. The module binds no keys
  (`keys = false`); its Annotate actions stay in the Rex command palette.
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
  merges the orchestrator removes the workmux seat and runs `jj-tidy`; a
  top-level conversation is the person's review record and is never deleted
  automatically.
- `jjpush` only pushes changes descended from `main`. If it refuses, run
  `jjwork` first.
- One long-lived branch: `main`. Every other branch is ephemeral and
  auto-created by `jjpush` from the workmux seat handle or the commit
  description; never push a named branch by hand.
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
(commit, describe, push), `workmux-seats` (workmux seats, worktrees and
isolation).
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
