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
workspace at `main@origin` and starts `opencode2` in it; in a running TUI,
`ctrl+alt+n` creates the workspace without a TUI and opens a conversation at it
in a new tab. The Rex window and the OpenCode conversation tabs are views;
closing either - even the last one - never releases the jj claim or an open PR.
`seat-title` runs `jjseat title` when OpenCode reports a root session title,
which renames the workspace, the change description and, for the active
conversation, the Rex window in one guarded step. Each conversation keeps its
own claim in the TUI that has shown it; the shared tab store does not let one
Rex pane claim another pane's conversations.

One writer per workspace. The orchestrator is the only writer in a seat; it may
delegate read-only checks to `explore` and `reviewer` subagents, never a second
writer.

## When to Use

Activate this skill when:

- You are working in a `jjseat` seat and need the lifecycle or cleanup rules
- A second agent session is active on the same repository
- A task would collide with in-progress undescribed work

Do not create a workspace for a small sequential task. A session that starts in
the primary checkout must stop and ask the person to open a seat with
`ctrl+alt+n` in the TUI; `ctrl+alt+t` opens a plain Rex shell. The agent never
creates a second workspace.

## Lifecycle

1. Start. The person opens a seat:

   ```text
   ctrl+alt+n            # TUI: new conversation in a fresh seat
   ctrl+alt+t            # Rex: plain shell in the current session
   jjseat new <task>     # shell: create a seat and start a TUI
   ```

   A bare `?` is typed into the terminal; the Rex help stays on the prefix
   (`ctrl+b shift+/`).

   `jjseat new` creates `<base>/ws-<slug>` (default base
   `~/.local/share/jjseat`) at `main@origin` with the description
   `<name>: started from main@origin`, runs `direnv allow` only when the
   workspace `.envrc` matches `main@origin`, then execs `opencode2`. In the TUI,
   the new-seat plugin calls `jjseat new --no-exec`, reads the returned
   directory, creates the session there, and focuses its tab. A named workspace
   that already exists reopens when idle and refuses when a live process or
   OpenCode tab claim holds it. Filler collisions get `-2..-9`.

2. Claim the title. Do not invent a title if the plugin is off. Filler
   descriptions matching `^t-[0-9]{4,6}(-[0-9])?: started from main@origin$`
   are replaceable once; a real description is never rewritten. The plugin
   reads the session's location, not the TUI's launch cwd, and claims only
   sessions this TUI has shown, so a background conversation in another pane is
   not renamed by this one. If the agent describes the change before the title
   arrives, the workspace and description stay, and at most the Rex window
   label is refreshed.

3. Work. Run `jjwork` once at session start. Keep the review packet current:

   ```text
   /review   # rewrite REVIEW.md from jj status and the diff stat
   /done     # only after the PR is merged or the seat is empty
   ```

   Keep status to `done | next | needs you`; never paste transcripts.
   `REVIEW.md` is gitignored: it is workspace-local state, and an untracked
   packet would be snapshotted by jj and block the `/done` state check.

4. Finish. `/done` calls `jjseat done --mark`, which runs the same state and
   PR checks as removal, writes the local `done/<workspace>` bookmark at
   `<workspace>@`, and writes `<base>/<workspace>.done`. It removes nothing.
   Close the conversation's OpenCode tab; the Rex window stays for its other
   conversations, and the daily `jjseat gc` reclaims the seat after the live
   process is gone.

5. Reclaim. `jjseat gc` scans only workspaces under its base and skips the
   primary, the current workspace and legacy workspaces. It keeps parked
   workspaces, unpushed/in-flight/conflicted work, live processes, recent
   sessions and entries inside the age gate (empty + empty description 6 h,
   otherwise 24 h), and runs the PR guard before removing `empty`/`merged` work
   or a marked seat. `--dry-run` prints every decision and changes nothing; the
   first live pass is a dry run.

   Removal is `jj workspace forget` plus `rip <dir>`. The commit stays in the
   repository and the directory goes to the shared graveyard; restore with
   `rip -s`, then `rip -u <graveyard path>`. The original path is not a valid
   `rip -u` argument.

6. Park. When a seat waits on the outside world:

   ```text
   jjseat wait [reason...]   # write <base>/<workspace>.wait
   jjseat go                 # release it
   ```

   `jjseat gc` keeps a parked workspace whatever its commit state. Waits older
   than `JJSEAT_WAIT_STALE_DAYS` (default 14) are reported as stale. `/done`
   clears the wait marker.

## Commands

```text
jjseat new [--no-exec] [name]         create/reopen, direnv allow, exec opencode2
jjseat open [--force] <name>          reopen an idle workspace; clear .done
jjseat title [--dir <path>] [--no-window] <text...>
                                      claim a filler description + Rex window
jjseat session-dir <id>               print a live OpenCode session's directory
jjseat done [--mark|--force] [name]   safety-checked forget + rip
jjseat rm --force <name>              explicit discard only
jjseat ls                             diagnostic table
jjseat gc [--dry-run]                 age/liveness/session/PR-aware reclaim
jjseat wait [reason...] / go          park / release
```

`--force` on `done` skips only the live/session refusal; the state and PR
checks still apply. `rm --force` is the only discard: it refuses the primary,
the current workspace, a checkout outside the base and a live process, then
forgets and rips after the "DISCARDS WORK" warning. `/done` never calls it.

The session hold is `JJSEAT_SESSION_AGE` (default 7 days): an unarchived
OpenCode session whose `session_v2.directory` is the workspace keeps it. The
query opens `OPENCODE_DB` (default
`~/.local/share/opencode/opencode.db`) read-only and is silent when the DB or
schema is absent.

## Safety

- Scope is the jjseat base. `done`, `rm`, `gc`, `title`, `wait` and `go` refuse
  or skip the primary checkout, legacy workspaces and checkouts elsewhere.
  `open` may reopen an existing workspace but never mutates it beyond clearing
  its `.done` marker.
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
