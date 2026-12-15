---
description: Write the review walkthrough for the human
---
!`jjseat workers --json 2>&1`

Write the walkthrough for the target worker's review in chat, one page: the
summary, then the ordered notes. Use the workspace and seat reported above, or
the one named in the conversation. The pane is the human's surface: do not open
or drive tuicr and do not add the notes as review comments.

1. Read the seat diff (`jj diff -r <workspace>@`) and the worker's report.
   The worker's session title is `w: <task> · <short orchestrator title>`, so
   the title names this orchestrator; the workspace slug stays the bare task.
2. Write one summary paragraph and the ordered notes with `file:line`, in
   review order. The report names the checks that ran; a heavy check
   (`nix flake check`, `prek`, `namaka`, the package eval) that has not taken
   the host's `heavy` slot yet is named as pending, not as passed.
3. End with "review is ready; press ctrl+alt+r" so the human opens the seat
   review. The human comments in the pane and decides there; do not ask for a
   chat decision.

On a follow-up, read the human's comments with `tuicr review list` and
`tuicr review comments`, tell the worker to address them, and after the revised
report post the updated walkthrough with the same "review is ready; press
ctrl+alt+r" line.
