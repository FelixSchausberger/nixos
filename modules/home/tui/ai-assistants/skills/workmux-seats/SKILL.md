---
name: workmux-seats
description: Use when running parallel AI agents on the same repository, or when asked to isolate work in a workmux seat or jj workspace instead of the shared working copy. Covers the workmux seat lifecycle, one writer per worktree, safety rules and cleanup.
license: MIT
compatibility: opencode
---

## Role

Parallel-work isolation for jj repositories. Workmux creates a jj workspace
(and bookmark) per seat under `worktree_dir: ~/.local/share/wmseat/{project}`,
shared with the primary revision graph. Use a seat whenever two agents might
touch the same repo concurrently - sessions sharing one working copy
interleave edits and produce conflicted bookmarks.

The primary checkout (`/per/etc/nixos`) is reserved for the user and the comin
reconciler. The orchestrator runs at the primary but is read-only; every
writer works in its own workmux worktree.

## Seat model

The handrail runs agents inside Rex. Three layers do not map onto the seat:

- Rex session - the UI container for the servers the client is connected to.
- Rex window (tab) - a layout inside the session; the view for one agent.
- Rex block (pane) - one real terminal (`block:<id>`).

A seat is a workmux handle with its jj workspace, branch and bookmark, not the
window or an OpenCode tab. The human opens the primary OpenCode TUI and starts
a fresh orchestrator with `+ New session`; orchestrator sessions belong in the
primary (`+` in a worker window is not a way to start an orchestrator), and the
server workflow plugin refuses an orchestrator outside the primary canonical
directory. The first prompt is admitted only after the plugin verifies the
primary checkout is a clean jj working copy and refreshes it onto
`main@origin`; `/sessions` titles carry `o:` for orchestrators and `w:` for
workers. The orchestrator is read-only and uses read, glob and grep for checks,
does not edit the repository and may dispatch only the read-only
`design-auditor` subagent during the plan gate; workers do not spawn
subagents. The orchestrator creates a worker seat:

```bash
workmux spawn <task> --base main@origin --prompt-file <brief>
```

The wrapper validates the orchestrator `OPENCODE_SESSION_ID` and a readable
brief, runs the pinned workmux with `WORKMUX_TEST=1` and `add <task> --headless
--json --base <ref>`, then creates the worker session on the shared OpenCode
server (`agent: worker`, `title` set to the handle, `metadata.workmux`
owner/handle) and queues the brief with delivery queue. No Rex window or shell
split opens at spawn; the seat stays a workmux headless worktree. The wrapper
still resolves a missing `REX_BLOCK` from the live `rex-seat` claim for
`OPENCODE_SESSION_ID` (failing closed without a live claim instead of falling
back to tmux) and defaults `REX_SERVER` to `/run/user/<uid>/rex/server.sock`.

Workmux creates the jj workspace and handle bookmark on the base commit; the
`post_create` hook then moves that bookmark onto the seat working copy when
`.jj` exists, so `jjpush` publishes the handle as the PR head. `jj-tidy` keeps
active workmux seat bookmarks (the handle bookmark and the recorded PR head
from `workmux.worktree.<handle>.pr-head` metadata) until `workmux remove`
clears the metadata, and `jjpush` restores a missing handle bookmark from that
metadata before falling back to a description-derived name. Plain `workmux send
<handle> <message>` resolves the seat with `workmux path`, finds the worker
session for that directory whose `metadata.workmux.handle` matches, and queues
the message through the shared server prompt API; upstream options and seats
without a matching session pass through to the patched `workmux send`.

The configured workmux panes (the `native-worker` agent pane plus a shell
split) are created only when a worker window is opened on demand from the
dashboard Worktrees view. That agent pane runs `opencode-native-worker` without
`--prompt`: it looks up the seat's worker session by working directory and
handle, attaches with `OPENCODE_WORKMUX_DISABLE_STATUS=1`, and the status
plugin maps that to the upstream disabled env so the opened view adds no
sidebar/dashboard agent row. Pane-backed seats created with `workmux add` still
receive the invoking orchestrator session id as
`OPENCODE_WORKMUX_ORCHESTRATOR_SESSION_ID`; the patched status plugin reports it
with every hook, the patched workmux stores it in agent state and wakes it only
on a pane-backed worker working/waiting to done transition. Background workers
have no pane or status row, so their queued report prompt wakes the
orchestrator instead. The patched status plugin also counts active worker
sessions whose `metadata.workmux.owner` matches the current orchestrator root
and reports the count as `working_workers`; the patched workmux stores it on
the agent row and the sidebar `{workers}` token renders `N working` when N > 0
(empty at zero) through the configured sidebar templates.
`workmux/setup.json` declines every agent and skill prompt, `nerdfont: true`
and `auto_update_check: false` are managed, and the patched `workmux-status`
plugin sits outside OpenCode's auto-discovered `plugins/` directory. The worker
is the only writer in that worktree; a writer session that starts in the
primary must stop and ask the orchestrator to create a seat. The agent never
creates a second workspace or worktree.

## Lifecycle

1. Start. The human opens the primary TUI and starts a fresh orchestrator with
   `+ New session` (`ctrl+alt+t` opens a plain Rex shell in the current
   session); the first prompt is guarded and refreshes the primary checkout.
   The orchestrator writes the brief under
   `~/.local/state/opencode/orchestrator/<task>-<epoch>/` and runs
   `workmux spawn <task> --base main@origin --prompt-file <brief>`.
   The brief names the task, acceptance checks, one or two skills, the report
   path outside the orchestrator state directory (for example
   `~/.local/state/opencode/workers/<task>.md`), the stop-before-push rule and
   `Orchestrator session: <OPENCODE_SESSION_ID>` as the prompt-queue target for
   the worker's report. Workers spawn as background shared-server sessions with
   no Rex window or shell split. No wizard runs: `WORKMUX_TEST=1`, declined
   setup entries and `nerdfont: true` keep first-run prompts off.

2. Work. The worker starts in the workmux worktree and runs `jjwork` once.
   It implements within the brief, validates with `nix fmt` and the heavy
   checks through the host's single slot, refreshes `REVIEW.md` with `/review`
   in the worktree root, writes its report at the brief's path, and stops
   before push with status `next` - human review. It queues one concise report
   prompt to the orchestrator session id from its brief with
   `opencode api post /api/session/<orchestrator-id>/prompt -d
   '{"text":"...","delivery":"queue"}'`; a blocked worker queues one
   `needs you` prompt and a landed worker queues one prompt with the merged PR
   URL. No polling, sleeping or repeated messages. Background workers have no
   pane, so the queued report prompt is the handoff that wakes the
   orchestrator; the workmux agent-status done transition queues a completion
   prompt only for pane-backed seats. Heavy validation takes the host's one
   slot: `heavy nix flake check`, `heavy prek run --all-files`, `heavy namaka
   check` and the package instantiation eval wait on `nix-heavy.slot`, so
   several workers validate one at a time. `nix fmt`, edits, reads and `jj` run
   outside it. A slot refusal exits 75; wait and retry instead of running the
   command raw.

3. Review. The human monitors with `workmux sidebar`, `workmux dashboard` and
   `workmux status`; the sidebar orchestrator tile shows `{workers}`, the live
   count of its active worker sessions. In Rex, `ctrl+alt+w` toggles the
   workmux dashboard in a floating layer over the focused pane's working
   directory, and the layer closes when the dashboard quits. The dashboard
   Worktrees view lists seats
   and Enter opens a worker window on demand (the configured agent pane plus
   shell split). Machine-readable state is `workmux list --json` and `workmux
   status --json`. The worker's queued report prompt wakes the orchestrator
   (the completion prompt remains for pane-backed seats only), which reads the
   report and `REVIEW.md`, posts the review summary and waits for the human's
   decision without polling. The human reviews the diff in an opened worker
   window's shell pane with tuicr or the dashboard diff, reads `REVIEW.md` and
   the report, and conveys the decision in chat. There are no review chords;
   the completion wake is only a queued prompt to the owning orchestrator
   naming the seat and worktree, and the orchestrator never starts, focuses or
   drives tuicr. `workmux wait` applies to pane-backed agents only.

4. Land. On approval the orchestrator relays with
   `workmux send <handle> "the human approved; land it"`. The worker runs
   `heavy prek run --all-files`, `jjpush` (PR + auto-merge), watches
   `gh pr checks`, fixes mechanical or CI-only failures, updates the report
   with the PR URL and merged state, queues one prompt with the merged PR URL,
   and stops. Behavior changes return to the human for re-review before
   landing; no force, no manual merge, no second writer. A follow-up stays in
   the same handle and worktree.

5. Cleanup. The orchestrator verifies the merge with `gh pr view`/`gh pr
   checks`, then runs `workmux remove <handle> --keep-branch` from the primary
   and `jj-tidy`. The `pre_remove` hook (`wmseat-policy pre-remove`) is
   fail-closed: it queries the handle, the PR head recorded in workmux worktree
   metadata, and local bookmarks on the worktree working-copy commit `@`
   (covering seats created before the `post_create` bookmark hook), requires
   every PR found to be `MERGED`, refuses an empty PR list unless
   `WMSEAT_ALLOW_REMOVE=1` is set (scratch/manual seats only, never OPEN or
   CLOSED), and refuses unreadable, malformed or unknown metadata and `gh`
   output. The hook runs before any window close or destructive cleanup, so a
   refusal leaves any window/agent pane and the worktree alive. `jj-tidy` keeps
   active workmux seat bookmarks until removal clears the metadata, so the
   merged seat still passes workmux's jj cleanup check without manual bookmark
   recreation, and the tidy after removal drops the leftover merged bookmark.
   `--keep-branch` keeps jjpush the only landing path; `workmux merge` is
   disabled by the `pre_merge` hook. After quarantine, the `post_quarantine`
   hook moves the worktree trash into the RIP graveyard instead of deleting
   it; restore with `rip -s` and `rip -u <graveyard path>`. On success the
   window closes and the jj workspace is forgotten; no markers, timers or
   review chords are involved.

## Commands

```text
workmux spawn <task> --base main@origin --prompt-file <brief>
                                      create background seat and worker session
workmux add <task> --base main@origin --prompt-file <brief> --background
                                      pane-backed seat with window and agent pane
workmux list [--json]                 handles, worktree state, PR/status
workmux status [--json]               pane/instance status
workmux send <handle> <message...>    queue on background worker session or pane
workmux wait <handle>                 wait on a pane-backed agent only
workmux sidebar | dashboard           human monitoring surfaces
workmux remove <handle> --keep-branch remove a merged seat, keep branch
WMSEAT_ALLOW_REMOVE=1 workmux remove <handle>
                                      scratch/manual seat with empty PR list
jj-tidy                               drop merged seat bookmarks and absorbed changes after removal
```

In Rex, `ctrl+alt+w` toggles the workmux dashboard as a floating layer over
the focused pane's working directory; the layer closes when the dashboard
quits.

## Safety

- One writer per worktree. The worker is the only writer in its seat; the
- One writer per worktree. The worker is the only writer in its seat; the
  orchestrator is read-only in the primary and may dispatch only the read-only
  `design-auditor` subagent. Workers do not spawn subagents. Do not create
  another workspace or worktree yourself.
- Completion wake is fail-safe and bounded and applies to pane-backed seats
  only: a background worker has no pane or status row, so its queued report
  prompt is the handoff. Only a pane-backed workmux working/waiting to done
  transition with a valid captured owner session id queues one prompt through
  the shared server prompt API. An absent or invalid owner id, an unavailable
  server or a gone session leaves status tracking intact and queues nothing;
  the helper runs on the transition edge with a short timeout, so one
  completion cannot loop or duplicate wakes.
- Removal fails closed. `workmux remove` requires PR state `MERGED` for every
  PR found on the handle, the recorded workmux PR head metadata and the local
  bookmarks on the worktree working-copy commit; an empty list requires
  `WMSEAT_ALLOW_REMOVE=1` and is only for scratch/manual seats; OPEN, CLOSED,
  unknown, malformed or a `gh` failure refuses. `workmux merge` stays disabled
  and removal never lands work; `jjpush` is the only landing path.
- Worktree cleanup goes to the shared RIP graveyard through the
  `post_quarantine` hook. `rip -s` lists graveyard entries; restore with
  `rip -u <graveyard path>`. `rip -d` destroys the whole graveyard, never pass
  it with operands.
- Agents run as the owning user and never need `sudo`: deploys happen through
  comin (origin `main`, `switch`) or `jjtest` (testing bookmark,
  `switch-to-configuration test`); rebuild validation commands stay with the
  user. Permanent switches are prohibited.
- One writer per clone. Do not run interactive jj mutations in the primary
  concurrently with another session; comin reconciles only the primary
  checkout, never rely on it to push a worktree.
- `REVIEW.md` is gitignored: it is worktree-local state and must not be added
  to a commit.
- Heavy checks share the host's one slot through `heavy`; do not bypass it or
  run two heavy commands concurrently.

## Naming and Revsets

Use one task string in the handle, the branch/bookmark and the description
prefix (`"<task>: ..."`). The worktree is
`~/.local/share/wmseat/<project>/<handle>`.

| Expression         | Meaning                              |
| ------------------ | ------------------------------------ |
| `working_copies()` | All workspaces' `@` commits          |
| `<handle>@`        | A specific workspace's working copy  |
| `@`                | The current workspace's working copy |

## Troubleshooting

- "Stale working copy" after another workspace rebased shared history: run
  `jj workspace update-stale`. This is normal, not an error.
- A secondary workspace in a colocated repo has no `.git`; the dev-shell `prek`
  wrapper supplies a throwaway repository and index. Run git-based tooling from
  the primary checkout when it bypasses `GIT_DIR`.
- `jj workspace list` shows every workspace and its root.
- `jj workspace forget` never deletes work; commits stay in the repository.
- `workmux` without a live Rex claim for `OPENCODE_SESSION_ID` refuses instead
  of falling back to tmux; open the conversation in the Rex TUI first.
- A manual seat created outside an OpenCode orchestrator session has no owner
  session id, so its done transition does not wake anything; status tracking
  and the dashboard still work.
- A background seat has no Rex window at spawn; open one on demand from the
  dashboard Worktrees view (`Enter`) and review in its shell pane.
