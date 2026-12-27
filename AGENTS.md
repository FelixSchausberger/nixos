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

The handrail seat manager is Rookery
(`modules/home/tui/ai-assistants/rookery.nix`), pinned as the `rookery` flake
input and configured through its Home Manager module with the shared base
`~/.local/share/ocws` (board TUI and GC timer off), plus the generic `rex-seat`
pane-claim bridge and server workflow plugin
(`modules/home/tui/ai-assistants/opencode/workflow-plugin/`). The OpenCode
server plugin from the same flake registers `rookery_delegate`, `rookery_send`
and `rookery_cleanup`, and its TUI part renders the owned active worker count
in the prompt footer. The seat lifecycle is covered by the `rookery-seats`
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
  dispatches Rookery workers and never edits the repository. Its only
  repository mutations are the Rookery plugin tools (`rookery_delegate`,
  `rookery_send`, `rookery_cleanup`) and the files it writes under
  `~/.local/state/opencode/orchestrator/`; it runs no jj mutation. During the
  plan gate it may dispatch only the read-only `design-auditor` subagent;
  workers never spawn subagents. Every writer works in its own Rookery jj
  workspace under the shared base `~/.local/share/ocws`. A writer session that
  starts in the primary must stop and ask the orchestrator to create a Rookery
  workspace. Do not create a workspace or worktree yourself. Never run a second
  writer in one workspace.
- A seat is a Rookery task/workspace and its OpenCode worker session, not a
  Rex window or OpenCode tab. The workspace directory is
  `~/.local/share/ocws/ws-<workspace>` (jj workspace named after the task id);
  no Rex window opens at delegate, and the human opens a workspace shell on
  demand with the Rex `rookery_open_seat` action (picker from `rookery ls
  --json`). Closing a tab or window never releases the jj workspace, its task
  or an open PR. One writer per workspace.
- The human opens the primary OpenCode TUI and starts a fresh orchestrator
  session with `+ New session` (or another new session started in the
  primary). Orchestrator sessions belong in the primary: a `+` in a worker
  window is not a way to start an orchestrator, and the server workflow plugin
  refuses an orchestrator outside the primary canonical directory. The first
  prompt is admitted only after the plugin verifies the primary checkout is a
  clean jj working copy and refreshes it onto `main@origin`; `/sessions` titles
  carry `o:` for orchestrators and `w:` for workers. The orchestrator writes
  the plan under `~/.local/state/opencode/orchestrator/<session-id>/plan.md`
  and audits it with the read-only `design-auditor` subagent (inline
  `design-audit` fallback); the human opens the plan with Rex's plan review
  action and the decision queues back to that session. After approval the
  orchestrator writes the brief and calls `rookery_delegate({title, brief})`:
  the plugin allocates the task id, creates the jj workspace with
  `ROOKERY_NO_MAINT=1 rookery create <id> --json`, records the report path
  `~/.local/state/opencode/workers/<id>.md`, creates the worker session on the
  shared OpenCode server (`agent: worker`, `title` set to the workspace,
  `metadata.rookery` owner/task/workspace), and queues the brief plus a
  generated seat-context block naming task id, workspace, report path and owner
  session id. The brief names the task, acceptance checks, one or two skills,
  the report path, the stop-before-push rule and `Orchestrator session:
  <OPENCODE_SESSION_ID>` from `printenv OPENCODE_SESSION_ID`; the report stays
  outside the orchestrator state directory because the worker may not edit it.
  Machine state is read-only `rookery ls --json`/`rookery why` and `gh pr
  view`/`gh pr checks`; do not poll or sleep. Plan review is human-opened via
  the Rex action; the fleet shortcut reference lives in `rex keymap`, not in
  agent instructions.
- Run `jjwork` at session start. The worker implements within the brief,
  validates with `nix fmt` and the heavy checks through the host's single slot
  (`heavy prek run --all-files`, `heavy namaka check`, `heavy nix flake check`
  and the package instantiation eval), refreshes `REVIEW.md` with `/review` in
  the workspace root, writes its report, and stops before push with status
  `next` - human review. It queues one concise prompt to the orchestrator
  session id from the brief
  (`opencode api post /api/session/<orchestrator-id>/prompt` with `delivery:
  "queue"`) when the report is ready, when blocked (`needs you`) and after
  landing with the merged PR URL; no polling or repeated messages. Keep status
  to `done | next | needs you`; slot refusals exit 75 and wait/retry. Workers
  are background sessions: the queued report prompt is the handoff that wakes
  the orchestrator.
- The OpenCode `prompt.footer`, rendered by the Rookery TUI plugin part, shows
  the live count of active worker sessions owned through
  `metadata.rookery.owner`; worker sessions appear in `/sessions` with the
  `w:` title prefix. The human reviews a worker's diff in an opened workspace
  shell (`rookery_open_seat` in Rex) with tuicr or `REVIEW.md`, reads the report
  and conveys the decision in chat. The orchestrator never starts, focuses or
  drives tuicr; it reads the human's comments with `tuicr review list` and
  `tuicr review comments` when a follow-up arrives.
- On approval the orchestrator relays with
  `rookery_send({task, message: "the human approved; land it"})`. The worker
  runs `heavy prek run --all-files`, `jjpush` (PR + auto-merge), watches
  `gh pr checks`, fixes mechanical or CI-only failures, updates its report with
  the PR URL and merged state, queues one prompt with the merged PR URL, and
  stops. Behavior changes return to the human for re-review; no force, no
  manual merge, no second writer. A follow-up stays in the same task and
  workspace.
- The orchestrator verifies the merge with `gh pr view`/`gh pr checks`, then
  calls `rookery_cleanup({task, pr})`. The plugin re-verifies the PR state with
  `gh pr view <pr> --json state,url`, records the fact, refuses removal unless
  the state is merged, and otherwise marks the task done and runs `rookery
  clean --apply`; the cleanup gate refuses closed, open, unknown, unreadable or
  failed checks and never forces removal. The removed workspace goes to the
  shared RIP graveyard; restore with `rip -s` and `rip -u <graveyard path>`.
- `rex-seat` is the minimal generic Rex pane-claim bridge Rookery reads to map
  an OpenCode session to its pane.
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
  merges the orchestrator verifies it with `gh pr view`/`gh pr checks` and runs
  `rookery_cleanup`; a top-level conversation is the person's review record
  and is never deleted automatically.
- `jjpush` only pushes changes descended from `main`. If it refuses, run
  `jjwork` first.
- One long-lived branch: `main`. Every other branch is ephemeral and
  auto-created by `jjpush` from the commit description (or a Rookery workspace
  bookmark); never push a named branch by hand.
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
(commit, describe, push), `rookery-seats` (Rookery workspaces, plugin tools and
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
