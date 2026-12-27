---
name: rookery-seats
description: Use when running parallel AI agents on the same repository, or when asked to isolate work in a Rookery workspace instead of the shared working copy. Covers the Rookery workspace lifecycle, plugin tools, one writer per workspace, safety rules and cleanup.
license: MIT
compatibility: opencode
---

## Role

Parallel-work isolation for jj repositories. Rookery creates a jj workspace
per task under its configured base (`~/.local/share/ocws`, directory
`ws-<workspace>`), shared with the primary revision graph. Use a Rookery
workspace whenever two agents might touch the same repo concurrently - sessions
sharing one working copy interleave edits and produce conflicted bookmarks.

The primary checkout (`/per/etc/nixos`) is reserved for the person and the
comin reconciler. The orchestrator runs at the primary but is read-only; every
writer works in its own Rookery workspace.

## Seat model

The handrail runs agents inside Rex. Three UI layers do not map onto a seat:

- Rex session - the UI container for the servers the client is connected to.
- Rex window (tab) - a layout inside the session; the view for one agent.
- Rex block (pane) - one real terminal (`block:<id>`).

A seat is a Rookery task/workspace and its OpenCode worker session, not the
window or an OpenCode tab. The human opens the primary OpenCode TUI and starts
a fresh orchestrator with `+ New session`; orchestrator sessions belong in the
primary, and the server workflow plugin refuses an orchestrator outside the
primary canonical directory. The first prompt is admitted only after the
plugin verifies the primary checkout is a clean jj working copy and refreshes
it onto `main@origin`; `/sessions` titles carry `o:` for orchestrators and
`w:` for workers. The orchestrator is read-only and uses read, glob and grep
for checks, does not edit the repository and may dispatch only the read-only
`design-auditor` subagent during the plan gate; workers do not spawn
subagents.

The orchestrator creates a worker seat with the `rookery_delegate` OpenCode
plugin tool, not a shell command:

- `rookery_delegate({title, brief})` allocates a task id with `rookery task add
  --json`, creates the jj workspace named after the task id with
  `ROOKERY_TASK_ASSIGN=<id> ROOKERY_NO_MAINT=1 rookery create <id> --json`,
  records the report path with `rookery task fact <id> --report
  ~/.local/state/opencode/workers/<id>.md`, creates the worker session on the
  shared OpenCode server (`agent: worker`, `title` set to the workspace,
  `metadata.rookery` owner/task/workspace), and queues the brief plus a
  generated Rookery seat-context block naming the task id, workspace, report
  path and owner session id. No Rex window or shell split opens at delegate.
  A partial failure keeps the task and workspace and returns their ids with the
  error for the orchestrator to report.
- `rookery_send({task, message})` resolves the task's workspace from `rookery
  ls --json`, finds exactly one root worker session matching
  `metadata.rookery.task`/`workspace` in that directory, and queues the
  message. It refuses missing or ambiguous sessions. This is the follow-up and
  approval relay path.
- `rookery_cleanup({task, pr})` runs `gh pr view <pr> --json state,url`, maps
  `OPEN`/`MERGED`/`CLOSED`, records the fact with `rookery task fact <task>
  --pr <url> --pr-state <state>`, and refuses removal unless the state is
  `merged`. Only a merged PR runs `rookery task done <task>` and `rookery clean
  --apply`; it never passes `--force`, never calls `rm` and never deletes
  directories directly.

All three tools refuse callers that are not a root orchestrator session and
derive ownership from the tool context, never from model input. The
orchestrator's read-only shell allowlist adds `rookery review <task>`,
`rookery ls --json`/`rookery ls` and `rookery why <task>` for inspection and
the review handoff; mutating Rookery commands stay denied. Workers get no
Rookery shell access: `rookery *` is denied.

## Lifecycle

1. Start. The human opens the primary TUI and starts a fresh orchestrator;
   the first prompt is guarded and refreshes the primary checkout. The
   orchestrator writes the plan under
   `~/.local/state/opencode/orchestrator/<session-id>/plan.md`, audits it with
   the read-only `design-auditor` subagent (inline `design-audit` fallback),
   announces it for review, and halts for approval. After plan approval the
   orchestrator writes the brief and calls `rookery_delegate({title, brief})`.
   The brief names the task, acceptance checks, one or two skills, the
   stop-before-push rule and `Orchestrator session: <OPENCODE_SESSION_ID>` as
   the prompt-queue target for the worker's report; the generated seat-context
   block names the report path under `~/.local/state/opencode/workers/<task>.md`
   and the owner session id. Name the heavy checks as `heavy <command>` so the
   worker queues for the host's one slot instead of stacking evaluations.

2. Work. The worker starts in its Rookery jj workspace and runs `jjwork` once.
   It implements within the brief, validates with `nix fmt` and the heavy
   checks through the host's single slot, refreshes `REVIEW.md` with `/review`
   in the workspace root, writes its report at the brief's report path, and
   stops before push with status `next` - human review. It queues one concise
   report prompt to the orchestrator session id from its brief with
   `opencode api post /api/session/<orchestrator-id>/prompt -d
   '{"text":"...","delivery":"queue"}'`; a blocked worker queues one
   `needs you` prompt and a landed worker queues one prompt with the merged PR
   URL. No polling, sleeping or repeated messages. `nix fmt`, edits, reads and
   `jj` run outside the heavy slot; `heavy nix flake check`,
   `heavy prek run --all-files`, `heavy namaka check` and the package
   instantiation eval wait on `nix-heavy.slot`. A slot refusal exits 75; wait
   and retry instead of running the command raw.

3. Review. The worker's queued report prompt wakes the owning orchestrator
   session. The orchestrator reads the report and `REVIEW.md`, posts a one-page
   review summary in chat, and waits for the human's decision without polling.
   The OpenCode prompt footer, rendered by the Rookery TUI plugin part, shows
   the live count of active worker sessions owned by the current orchestrator
   through `metadata.rookery.owner`; worker sessions appear in `/sessions`
   with the `w:` prefix. The human opens a workspace shell with the Rex
   `rookery_open_seat` action, which picks a workspace from `rookery ls
   --json` and opens a shell in that workspace directory, then reviews the diff
   with tuicr or reads `REVIEW.md` and the report and conveys the decision in
   chat. The orchestrator never starts, focuses or drives tuicr; it reads the
   human's comments with `tuicr review list` and `tuicr review comments` when a
   follow-up arrives. `REVIEW.md` is gitignored worktree-local state and is
   never committed.

4. Land. On approval the orchestrator relays with
   `rookery_send({task, message: "the human approved; land it"})`. The worker
   runs `heavy prek run --all-files`, `jjpush` (PR + auto-merge), watches
   `gh pr checks`, fixes mechanical or CI-only failures, updates the report
   with the PR URL and merged state, queues one prompt with the merged PR URL,
   and stops. Behavior changes return to the human for re-review before
   landing; no force, no manual merge, no second writer. A follow-up stays in
   the same task and workspace.

5. Cleanup. The orchestrator verifies the merge with `gh pr view`/`gh pr
   checks`, then calls `rookery_cleanup({task, pr})`. The plugin re-verifies
   the PR state with `gh pr view <pr> --json state,url`; a missing `gh`,
   timeout, unknown state or non-merged state refuses removal and returns the
   state. Only a merged PR records the fact, marks the task done and runs
   `rookery clean --apply`. The cleanup gate requires the task done, every
   workspace in its subtree free of wait, live process, unpushed, in-flight or
   conflict states, every recorded PR merged (a recorded closed, open, unknown
   or missing state blocks), every recorded report path present, and every
   child task done. The cleanup gate removes the workspace through the shared
   RIP graveyard; restore with `rip -s` and `rip -u <graveyard path>`. Never
   force removal. The CLI read-only handoff is `rookery review <task>`.

## Commands

```text
rookery ls --json                     read-only workspace rows (task, workspace, path, state, ...)
rookery why <task>                    explain each cleanup-gate condition for a root task
rookery review <task>                 read-only review handoff: PRs, reports, workspace commands
```

Mutating Rookery commands (`create`, `task`, `clean`, `done`, `rm`, `gc`,
`reap`) belong to the Rookery plugin tools for the orchestrator or to the
person; agents do not run them from an orchestrator shell, and workers are
denied `rookery *` entirely. In Rex, `rookery_open_seat` opens the workspace
shell picker from `rookery ls --json`.

## Safety

- One writer per workspace. The worker is the only writer in its Rookery
  workspace; the orchestrator is read-only in the primary and may dispatch only
  the read-only `design-auditor` subagent. Workers do not spawn subagents. Do
  not create another workspace or worktree yourself.
- Cleanup fails closed. `rookery_cleanup` removes only after a verified merged
  PR, never forces, and sends the workspace directory to the shared RIP
  graveyard. `rip -s` lists graveyard entries; restore with `rip -u
  <graveyard path>`. `rip -d` destroys the whole graveyard, never pass it with
  operands.
- The workspace base stays `~/.local/share/ocws`; the module sets it
  explicitly because the runtime default follows a writable parent of cwd.
  The Rookery board TUI and GC timer stay off.
- Agents run as the owning user and never need `sudo`: deploys happen through
  comin (origin `main`, `switch`) or `jjtest` (testing bookmark,
  `switch-to-configuration test`); rebuild validation commands stay with the
  user. Permanent switches are prohibited.
- One writer per clone. Do not run interactive jj mutations in the primary
  concurrently with another session; comin reconciles only the primary
  checkout, never rely on it to push a workspace.
- Heavy checks share the host's one slot through `heavy`; do not bypass it or
  run two heavy commands concurrently.

## Naming and Revsets

Use one task string in the task id, workspace name and description prefix
(`"<task>: ..."`). The workspace directory is
`~/.local/share/ocws/ws-<workspace>`.

| Expression         | Meaning                              |
| ------------------ | ------------------------------------ |
| `working_copies()` | All workspaces' `@` commits          |
| `<workspace>@`     | A specific workspace's working copy  |
| `@`                | The current workspace's working copy |

## Troubleshooting

- "Stale working copy" after another workspace rebased shared history: run
  `jj workspace update-stale`. This is normal, not an error.
- A secondary workspace in a colocated repo has no `.git`; the dev-shell `prek`
  wrapper supplies a throwaway repository and index. Run git-based tooling from
  the primary checkout when it bypasses `GIT_DIR`.
- `jj workspace list` shows every workspace and its root.
- `jj workspace forget` never deletes work; commits stay in the repository.
- A workspace is created only by `rookery_delegate` (or the person's Rookery
  CLI); a writer session that starts in the primary stops and asks the
  orchestrator to create one.
