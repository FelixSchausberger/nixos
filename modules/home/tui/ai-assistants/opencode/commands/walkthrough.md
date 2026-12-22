---
description: Write the review walkthrough for the human
---
!`workmux list --json 2>&1`

Write the walkthrough for the target workmux worker's review in chat, one
page: the summary, then the ordered notes. Use the handle, worktree and status
reported above, or the one named in the conversation. The review surface is
the human's: in a worker window opened on demand from the dashboard Worktrees
view (`Enter`) with tuicr in its shell pane, or in the dashboard diff. Do not
open or drive tuicr and do not add notes as review comments.

1. Read the worker's diff (`jj diff -r <handle>@`) and the worker's report.
   The worktree is under the configured `worktree_dir`
   (`~/.local/share/wmseat/<project>/<handle>`).
2. Write one summary paragraph and the ordered notes with `file:line`, in
   review order. The report names the checks that ran; a heavy check
   (`nix flake check`, `prek`, `namaka`, the package eval) that has not taken
   the host's `heavy` slot yet is named as pending, not as passed.
3. Ask the human to review in a worker window opened on demand from the
   dashboard Worktrees view or in the dashboard diff, and convey the decision
   in chat; do not claim a review shortcut or ask for a decision in a review
   pane.

On a follow-up, read the human's comments with `tuicr review list` and
`tuicr review comments`, relay the request with `workmux send <handle> ...`,
and after the revised report post the updated walkthrough.
