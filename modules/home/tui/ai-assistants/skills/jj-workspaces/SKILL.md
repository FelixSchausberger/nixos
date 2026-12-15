---
name: jj-workspaces
description: Use when running parallel AI agents on the same repository, or when asked to isolate work in a jj workspace instead of the shared working copy. Covers the jjseat seat lifecycle, safety rules and cleanup.
license: MIT
compatibility: opencode
---

## Role

Parallel-work isolation for jj repositories. jj workspaces are jj's equivalent
of git worktrees: separate directories with their own `@` (working-copy commit)
sharing one revision graph. Use them whenever two agents might touch the same
repo concurrently - sessions sharing one working copy interleave edits and
produce conflicted bookmarks (observed failure mode).

The primary checkout (`/per/etc/nixos`) is reserved for the user and the comin
reconciler. Agents work in a seat.

## Seat model

The handrail runs agents inside Rex. Three layers do not map onto the claim:

- Rex session - the UI container for the servers the client is connected to.
- Rex window (tab) - a layout inside the session; the view for one agent.
- Rex block (pane) - one real terminal.

The seat is the jj workspace, not the window. `jjseat new` creates the
workspace at `main@origin` and starts the worker TUI in it; the TUI shortcut
`ctrl+alt+n` opens a new orchestrator conversation in a new OpenCode tab in the
current TUI, at the primary. The Rex window and the OpenCode conversation tabs
are views;
closing either - even the last one - never releases the jj claim or an open PR.
`seat-title` prefixes a root session title with its agent role (`o:` for
orchestrators, `w:` for workers) and, in a Rex pane, runs `jjseat title` with
the unprefixed text when OpenCode reports the title, which renames the
workspace, the change description and, for the active conversation, the Rex
window in one guarded step. Each conversation keeps its own claim in the TUI
that has shown it; the shared tab store does not let one Rex pane claim another
pane's conversations.

One writer per workspace. A worker is the only writer in its seat; the
orchestrator is the read-only primary and never edits the repository. It uses
read, glob and grep for checks and does not spawn subagents.

## Orchestrated workers

The orchestrator spawns a worker in a fresh seat at `main@origin`; the owner
marker is the one-writer guard, not a popup or tab:

```text
jjseat spawn <task> --brief <path> [--report <path>] [--agent worker]
jjseat workers [--json | --short] [--orchestrator <session-id>]
jjseat tell <workspace> <message...>
jjseat tell-orchestrator [--dry-run] <workspace> <message...>
jjseat report [--dry-run] <workspace> [message...]
jjseat done --mark <workspace>
```

`spawn` creates the workspace, creates the root session at that directory with
the `worker` agent and `metadata.jjseat`, writes `<base>/<workspace>.owner`
(session, orchestrator, task, brief, report), then queues the brief as the
session's first prompt. It refuses an existing workspace name and a live owner.
Two caps bound a spawn: `JJSEAT_MAX_PER_ORCHESTRATOR` (default 2) counts the live
owner markers this orchestrator wrote, and `JJSEAT_MAX_WORKERS` (default 4)
counts every live marker on the host, so one orchestrator cannot take the whole
budget. Each refusal names its own cap; a manual seat records no orchestrator and
counts only against the host cap. The worker session title is
`w: <task> · <short orchestrator title>` (the orchestrator title stripped of
its `o:` role prefix and cut to one line, 24 characters); the workspace slug
and `metadata.jjseat.task` stay the bare task, so the seat and the jj history
keep the task-only name. A failed session creation leaves the fresh workspace
in place; the caller reports it instead of discarding it. The worker runs in
the background; the Workers command
(`ctrl+alt+w`, the palette, or `/workers`) opens its popup on demand; the owner
marker is the claim.

`workers` reports each owner's workspace, session, agent, jj state, session
outcome, PR and report. `tell` queues a prompt on the owner session.
`tell-orchestrator` queues the human's review-pane decision on the orchestrator
named in the owner marker and fails closed when that session is missing or
archived; `report` wakes the orchestrator with the worker's report path after
checking the report is non-empty. Neither removes the owner marker or marks the
seat done. `wait --dir <seat>` parks a seat from the primary, and `block` prints
this session's Rex block from the live `rex-seat` claim for callers that target
a Rex action. `done --mark`, `gc` and `rm` remove the owner marker with the
seat. `open` refuses a seat whose owner session is still unarchived and clears
the stale marker once it is archived; `--force` does not bypass the owner.

After the worker reports, the orchestrator confirms `REVIEW.md` and posts the
review summary in chat, ending with "review is ready; press ctrl+alt+r". The
human opens the seat review with `ctrl+alt+r`, which resolves from the focused
pane: an orchestrator tab opens the review of its own worker (one directly,
several through a picker showing task/state/outcome/PR, none with a toast), and
the review pane or a worker popup uses its own seat. The same chord closes the
review only when it shows that seat; another seat's review is replaced. The
human reads the packet with `ctrl+alt+p`, comments in the pane, and decides
with `ctrl+alt+a` (approve) or `ctrl+alt+f` (follow-up). The orchestrator never
starts, focuses or drives the TUI and never opens the layer itself. Both
decisions wake the orchestrator; the worker lands only after the orchestrator
relays the approval.

## When to Use

Activate this skill when:

- You are working in a `jjseat` seat and need the lifecycle or cleanup rules
- A second agent session is active on the same repository
- A task would collide with in-progress undescribed work

Do not create a workspace for a small sequential task. A writer session that
starts in the primary checkout must stop and ask the orchestrator to spawn a
worker; `ctrl+alt+t` opens a plain Rex shell. The agent never creates a second
workspace.

## Lifecycle

1. Start. The person opens a seat:

   ```text
   ctrl+alt+n            # OpenCode: new orchestrator tab at the primary
   ctrl+alt+t            # Rex: plain shell in the current session
   jjseat new <task>     # shell: manual worker seat and TUI
   ```

   A bare `?` is typed into the terminal; the Rex help stays on the prefix
   (`ctrl+b shift+/`).

   `jjseat new` creates `<base>/ws-<slug>` (default base
   `~/.local/share/jjseat`) at `main@origin` with the description
   `<name>: started from main@origin`, runs `direnv allow` only when the
   workspace `.envrc` matches `main@origin`, creates the worker session through
   the shared OpenCode API, then execs `opencode --session`. A named workspace
   that already exists reopens when idle and refuses when a live process or
   OpenCode tab claim holds it. Filler collisions get `-2..-9`.

   For orchestrated work the orchestrator runs
   `jjseat spawn <task> --brief <path>`; the new workspace stays at
   `main@origin`, the worker session carries `metadata.jjseat` and a title that
   names its orchestrator, and the Workers command opens its popup on demand.
   The worker is the only writer in that seat.

2. Claim the title. Do not invent a title if the plugin is off. Filler
   descriptions matching `^t-[0-9]{4,6}(-[0-9])?: started from main@origin$`
   are replaceable once; a real description is never rewritten. Role prefixes
   (`o:`, `w:`) are stripped before `jjseat title`, so the workspace,
   description and Rex label stay unprefixed. The plugin reads the session's
   location, not the TUI's launch cwd, and claims only sessions this TUI has
   shown, so a background conversation in another pane is not renamed by this
   one. If the agent describes the change before the title arrives, the
   workspace and description stay, and at most the Rex window label is
   refreshed.

3. Work. Run `jjwork` once at session start. Keep the review packet current:

   ```text
   /review   # rewrite REVIEW.md from jj status and the diff stat
   /done     # only after the PR is merged or the seat is empty
   ```

   Keep status to `done | next | needs you`; never paste transcripts.
   `REVIEW.md` is gitignored: it is workspace-local state, and an untracked
   packet would be snapshotted by jj and block the `/done` state check.
   An orchestrated worker writes its report at the path in the owner marker,
   runs `jjseat report <workspace>`, and stops before push; the orchestrator
   relays the human's review-pane decision, and the worker does not run `/done`
   or `jjseat done` before the orchestrator marks the seat.
   Heavy validation takes the host's one slot: `heavy nix flake check`,
   `heavy prek run --all-files`, `heavy namaka check` and the package
   instantiation eval wait on `nix-heavy.slot`, so several workers validate one
   at a time. `nix fmt`, edits and `jj` run outside it. A slot refusal exits 75;
   wait and retry instead of running the command raw.

4. Finish. `/done` calls `jjseat done --mark`, which runs the same state and
   PR checks as removal, writes the local `done/<workspace>` bookmark at
   `<workspace>@`, and writes `<base>/<workspace>.done`. It removes nothing.
   It also clears the owner marker and any wait marker. `done --mark` refuses
   `--force`; it may mark the current workspace, and it may mark another
   workspace only when that workspace's owner marker names the caller's
   `OPENCODE_SESSION_ID` as the orchestrator. For an orchestrated worker the
   orchestrator verifies the merge and runs `jjseat done --mark <workspace>`;
   the worker itself does not need jjseat.
   Close the conversation's OpenCode tab; the Rex window stays for its other
   conversations, and the daily `jjseat gc` reclaims the seat after the live
   process is gone.

5. Reclaim. `jjseat gc` scans only workspaces under its base and skips the
   primary, the current workspace and legacy workspaces. It keeps parked
   workspaces, unpushed/in-flight/conflicted work, live processes, recent
   sessions and entries inside the age gate (empty + empty description 6 h,
   otherwise 24 h), and runs the PR guard before removing `empty`/`merged` work
   or a marked seat. A workspace whose directory is missing is kept by default;
   `gc --force` or `JJSEAT_GC_MISSING=remove` is the explicit opt-in, and the
   parent, wait, owner, live, session, state and PR holds still apply. An
   unarchived owner keeps its seat regardless of `JJSEAT_SESSION_AGE`; only an
   archived owner releases it. `--dry-run` prints every decision and changes
   nothing; the first live pass is a dry run.

   Removal is `jj workspace forget` plus `rip <dir>`. The commit stays in the
   repository and the directory goes to the shared graveyard; restore with
   `rip -s`, then `rip -u <graveyard path>`. The original path is not a valid
   `rip -u` argument.

6. Park. When a seat waits on the outside world:

   ```text
   jjseat wait [--dir <path>] [reason...]  # write <base>/<workspace>.wait
   jjseat go                               # release it
   ```

   `jjseat gc` keeps a parked workspace whatever its commit state. Waits older
   than `JJSEAT_WAIT_STALE_DAYS` (default 14) are reported as stale. `/done`
   clears the wait marker.

## Commands

```text
jjseat new [--no-exec] [name]         create/reopen, direnv allow, exec opencode
jjseat open [--no-exec] [--force] <name>
                                      reopen an idle workspace; clear .done after
                                      a successful TUI exit
jjseat spawn <task> --brief <path> [--report <path>] [--agent worker]
                                      fresh worker seat, owner marker, queued brief
jjseat workers [--json | --short] [--orchestrator <session-id>]
                                      orchestrated workers: state, outcome, PR, report;
                                      --short is the terminal-safe picker listing;
                                      --orchestrator keeps one orchestrator's seats
jjseat tell <workspace> <message...>  queue a prompt on the owner session
jjseat tell-orchestrator [--dry-run] <workspace> <message...>
                                      queue the review-pane decision on the
                                      orchestrator named in the owner marker
jjseat report [--dry-run] <workspace> [message...]
                                      wake the orchestrator with the report path
jjseat block                          print this session's Rex block
jjseat primary                        print the primary checkout root
jjseat title [--dir <path>] [--no-window] <text...>
                                      claim a filler description + Rex window
jjseat session-dir <id>               print a live OpenCode session's directory
jjseat done [--mark] [--force] [name] safety-checked forget + rip
jjseat rm --force <name>              explicit discard only
jjseat ls                             diagnostic table
jjseat gc [--dry-run] [--force]       age/liveness/session/PR-aware reclaim
jjseat wait [--dir <path>] [reason...] / go
                                      park / release a seat, optionally by path
```

`--force` on `done` skips only the live/session refusal; it is refused with
`--mark`. The state and PR checks still apply. `rm --force` is the only discard:
it refuses the primary, the current workspace, a checkout outside the base and
a live process, then forgets and rips after the "DISCARDS WORK" warning. `/done`
never calls it.

The session hold is `JJSEAT_SESSION_AGE` (default 7 days): an unarchived
OpenCode session whose `session_v2.directory` is the workspace keeps it. The
owner marker is stronger: an unarchived owner keeps its seat even after that
window, and only an archived owner releases it. The query opens `OPENCODE_DB`
(default `~/.local/share/opencode/opencode.db`) read-only and is silent when
the DB or schema is absent.

## Safety

- Scope is the jjseat base. `done`, `rm`, `gc`, `title`, `wait` and `go` refuse
  or skip the primary checkout, legacy workspaces and checkouts elsewhere.
  `open` may reopen an existing workspace but never mutates it beyond clearing
  its `.done` marker or a stale owner marker.
- The owner marker is the one-writer guard for an orchestrated worker. `spawn`
  refuses a live owner and a cap breach (`JJSEAT_MAX_PER_ORCHESTRATOR` per
  orchestrator, `JJSEAT_MAX_WORKERS` per host); `open` refuses a seat whose
  owner session is still unarchived, and `--force` does not bypass it; an
  unarchived owner keeps the seat through `gc`; only an archived owner releases
  it. `done --mark` requires the current seat or an owner marker naming the
  caller's `OPENCODE_SESSION_ID` as the orchestrator; `gc` and `rm` clear the
  marker with the reclaimed seat. A popup or a tab is not a claim.
- A workspace whose jj root is unknown is skipped, never mapped to a fabricated
  base path that could match a legacy workspace.
- The PR guard is fail-closed. `empty` and `merged` are safe only when no
  remote bookmark carries an OPEN or unknown PR; an in-flight branch with no
  PR refuses. A `gh` failure keeps the workspace. Every guard record is
  newline-terminated so a partial line cannot be read as a safe verdict.
- Absorption is the primary finished-work check: a squash-merged PR counts as
  finished even though its draft commit is not an ancestor of `main@origin`.
- `jj-tidy` skips `done/*` bookmarks for the same reason it skips `audit/*`:
  the tag is deliberately local and its content is merged.
- `jj-tidy` also excludes `working_copies()` from abandonment candidates. A
  freshly created workspace `@` is childless and empty, so without the
  exclusion it would be "fully absorbed" and reset under a parallel agent.
- comin reconciles only the primary checkout; never rely on it to push a
  workspace.
- One writer per clone. Do not run interactive jj mutations in the primary
  concurrently with another session.

## Naming Convention

Use one task string in the workspace name and the description prefix
(`"<task>: ..."`) so `working_copies()` output is self-explanatory. The
directory is `<base>/ws-<slug>`; the workspace name is the slug (or a
collision suffix). A filler stays `t-<HHMMSS>` until the title arrives.

## Useful Revsets

| Expression         | Meaning                              |
| ------------------ | ------------------------------------ |
| `working_copies()` | All workspaces' `@` commits          |
| `<task>@`          | A specific workspace's working copy  |
| `@`                | The current workspace's working copy |

## Troubleshooting

- "Stale working copy" after another workspace rebased shared history: run
  `jj workspace update-stale`. This is normal, not an error.
- A secondary workspace in a colocated repo has no `.git`; the dev-shell `prek`
  wrapper supplies a throwaway repository and index. Run git-based tooling
  from the primary checkout when it bypasses `GIT_DIR`.
- `jj workspace list` shows every workspace and its root.
- `jj workspace forget` never deletes work; commits stay in the repository.
- `REVIEW.md` is ignored by design. Do not add it to a commit or remove the
  `.gitignore` entry: the `/done` state check depends on it.
