---
description: Refresh the one-page REVIEW.md packet
---
!`jj status 2>&1; echo; jj diff --stat -r main@origin..@ 2>&1`

Rewrite `REVIEW.md` in the workspace root, one page: Objective, Decisions,
Files in review order (why and what), Tests run, Risks, Open questions, Next
action. Do not change code or the description. Print the absolute path and a
one-line status.
