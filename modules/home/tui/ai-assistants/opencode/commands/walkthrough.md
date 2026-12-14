---
description: Add the walkthrough summary and ordered notes to the seat's tuicr review
---
!`jjseat workers --json 2>&1`

Add the walkthrough to the target worker's tuicr review. Use the workspace and
seat reported above, or the one named in the conversation. Do not start or
drive tuicr; the worker review Rex popup owns it.

1. Read the seat diff (`jj diff -r <workspace>@`) and the worker's report.
2. Find the persisted session:

   ```bash
   tuicr review list --repo <seat>
   ```

   If no session exists, ask the person to focus the review popup (the
   orchestrator starts it with `rex do -b <block> worker_review dir=<seat>`)
   and stop.
3. Add one review-level summary comment, omitting `--target-file`:

   ```bash
   tuicr review add --repo <seat> --session <slug> --type note \
     --username orchestrator "<summary>"
   ```

4. Add the ordered line or range notes:

   ```bash
   tuicr review add --repo <seat> --session <slug> \
     --target-file <path> --line <n> --end-line <m> --side new \
     --type note --username orchestrator "<note>"
   ```

   Use `--side old` for removed lines and `--side new` for added or unchanged
   lines. A line outside the diff stores but never renders, so re-read
   `tuicr review comments` afterwards and fix the anchor.
5. Optional: write `WALKTHROUGH.md` under the orchestrator state directory in
   the same order. The rdxt Markdown renderer shows it.
6. Refresh the popup with `rex do -b <block> worker_review dir=<seat>` so it
   loads the comments, then tell the person to focus it. The person decides in
   the pane: `ctrl+alt+a` approves, `ctrl+alt+f` requests a follow-up, and
   `ctrl+alt+p` opens `REVIEW.md` in rdxt. Do not ask for a chat decision, and
   do not add comments after the person has started reviewing unless they ask.
