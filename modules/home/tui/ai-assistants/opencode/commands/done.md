---
description: Finish the current jjseat task safely
---
!`jj status 2>&1; test -f REVIEW.md && echo REVIEW.md-present || echo REVIEW.md-missing`

Finish safely. If REVIEW.md is missing or stale, run /review and stop. Then
run `jjseat done --mark` and relay its output exactly. If it refused, stop
and explain the next safe action; never force, discard or remove anything.
If it marked the task done, print the workspace name and tell the person to
close this conversation's OpenCode tab; the Rex window stays for its other
conversations, and the daily `jjseat gc` reclaims the workspace, or run
`jjseat gc` from the primary. Do not close the shared Rex window.
