---
description: Write the review walkthrough for the human
---
!`rookery ls --json 2>&1`

Write the walkthrough for the target Rookery worker's review in chat, one
page: the summary, then the ordered notes. Use the task/workspace and status
reported above, or the one named in the conversation. The review surface is
the human's: a workspace shell opened with `rookery_open_seat` in Rex with
tuicr or `REVIEW.md`. Do not open or drive tuicr and do not add notes as review
comments.

1. Read the worker's diff (`jj diff -r <workspace>@`) and the worker's report.
   The workspace is under `~/.local/share/ocws/ws-<workspace>`.
2. Write one summary paragraph and the ordered notes with `file:line`, in
   review order. The report names the checks that ran; a heavy check
   (`nix flake check`, `prek`, `namaka`, the package eval) that has not taken
   the host's `heavy` slot yet is named as pending, not as passed.
3. Ask the human to review in the opened workspace shell or with tuicr and
   convey the decision in chat; do not ask for a decision in a review pane.

On a follow-up, read the human's comments with `tuicr review list` and
`tuicr review comments`, relay the request with `rookery_send`, and after the
revised report post the updated walkthrough.
