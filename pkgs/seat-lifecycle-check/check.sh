#!/usr/bin/env bash
# Deterministic workmux/jj seat bookmark lifecycle check:
# - jj-tidy preserves active seat bookmarks (empty seats and merged seats
#   whose workmux metadata still exists) but still removes leftovers;
# - jjpush restores a missing handle bookmark as the PR head, pushes it, and
#   records it in workmux worktree metadata;
# - after the squash merge and branch deletion, the policy allows removal
#   while local bookmarks still exist and after they are cleaned;
# - after workmux metadata is removed, jj-tidy drops the merged bookmark.
set -euo pipefail

fail() {
	printf 'FAIL: %s\n' "$*" >&2
	exit 1
}

ok() {
	printf 'ok: %s\n' "$*"
}

bookmark_exists() { # $1=repo, $2=name
	[ -n "$(cd "$1" && jj --ignore-working-copy --no-pager --color=never bookmark list \
		-r "bookmarks(exact:\"$2\")" -T 'name ++ "\n"' 2>/dev/null)" ]
}

set_gh_state() { # $1=head, $2=json
	local key
	key="$(printf '%s' "$1" | tr '/.' '__')"
	printf '%s\n' "$2" >"$FAKE_GH_STATE/$key.json"
}

export HOME="$TMPDIR/home"
mkdir -p "$HOME" "$FAKE_GH_STATE"
: >"$FAKE_GH_LOG"

scratch="$TMPDIR/lifecycle"
mkdir -p "$scratch"
git init -q --bare "$scratch/origin.git"
git init -q -b main "$scratch/repo"
cd "$scratch/repo"
git config user.name Test
git config user.email test@example.com

mkdir -p tools/scripts
printf '#!%s\nexit 0\n' "$CHECK_BASH" >tools/scripts/validate-commit-msg.sh
printf '#!%s\nexit 0\n' "$CHECK_BASH" >tools/scripts/forbid-corporate-strings.sh
chmod +x tools/scripts/validate-commit-msg.sh tools/scripts/forbid-corporate-strings.sh
printf 'base\n' >README.md
git add .
git commit -qm 'chore: base'
git remote add origin "$scratch/origin.git"
git push -q origin main
jj git init --colocate >/dev/null
jj config set --repo user.name Test >/dev/null
jj config set --repo user.email test@example.com >/dev/null
# Keep the local seat commit when the remote branch disappears so this check
# exercises the bookmark cleanup path where workmux's jj removal check still
# sees the local history instead of jj abandoning it during fetch.
jj config set --repo git.abandon-unreachable-commits false >/dev/null
jj git fetch >/dev/null

handle='seat-demo'
seat="$scratch/$handle"
jj workspace add --colocate --name "$handle" -r 'main@origin' "$seat" >/dev/null
cd "$seat"
jj bookmark create "$handle" -r '@-' >/dev/null
jj bookmark set "$handle" -r '@' >/dev/null
# workmux records its worktree metadata from the invocation directory (the
# primary checkout for the orchestrator's `workmux add`).
(
	cd "$scratch/repo"
	git config --local "branch.$handle.workmux-base" 'main@origin'
	git config --local "workmux.worktree.$handle.bookmark" "$handle"
	git config --local "workmux.worktree.$handle.mode" window
)
bookmark_exists "$seat" "$handle" || fail 'post_create bookmark was not created'
ok 'seat created with handle bookmark on @'

# An unrelated empty leftover bookmark is still cleaned; the active empty seat
# bookmark is preserved even though its content matches main@origin.
jj bookmark create leftover-empty -r 'main@origin' >/dev/null
"$JJ_TIDY" >/dev/null 2>"$TMPDIR/tidy-empty.err"
bookmark_exists "$seat" "$handle" || fail 'jj-tidy deleted the empty active seat bookmark'
if bookmark_exists "$seat" leftover-empty; then
	fail 'jj-tidy left an unrelated merged bookmark'
fi
grep -qF "keeping active workmux seat bookmark: $handle" "$TMPDIR/tidy-empty.err" ||
	fail 'jj-tidy did not report keeping the active seat bookmark'
ok 'jj-tidy preserves the active seat bookmark and cleans leftovers'

# Simulate an old bug deleting the handle bookmark while empty, then land the
# seat work through jjpush: jjpush must restore the handle as PR head.
jj bookmark delete "$handle" >/dev/null
printf 'change\n' >change.txt
jj describe -m 'feat(seat): demo change' >/dev/null
if ! "$JJPUSH" >"$TMPDIR/jjpush.out" 2>&1; then
	cat "$TMPDIR/jjpush.out" >&2
	fail 'jjpush failed'
fi
bookmark_exists "$seat" "$handle" || fail 'jjpush did not restore the seat bookmark'
[ "$(git config --local --get "workmux.worktree.$handle.pr-head")" = "$handle" ] ||
	fail 'jjpush did not record the PR head in workmux metadata'
grep -qF "pr create --label auto-merge --head $handle" "$FAKE_GH_LOG" ||
	fail 'jjpush did not push the handle as the PR head'
git --git-dir="$scratch/origin.git" show-ref --verify --quiet "refs/heads/$handle" ||
	fail 'jjpush did not push the seat branch'
ok 'jjpush restores the seat bookmark and records PR head metadata'

# Simulate the squash merge landing on origin main and GitHub deleting the head
# branch, then fetch so the local remote bookmark is pruned.
git clone -q -b main "$scratch/origin.git" "$scratch/merger"
cd "$scratch/merger"
git config user.name Test
git config user.email test@example.com
printf 'change\n' >change.txt
git add change.txt
git commit -qm 'feat(seat): demo change (#1)'
git push -q origin main
git --git-dir="$scratch/origin.git" branch -D "$handle" >/dev/null
cd "$seat"
# Stop tracking the remote branch so fetch prunes the remote bookmark
# without deleting the local bookmark; the local history must survive until
# workmux remove clears the seat metadata.
jj bookmark untrack "$handle" --remote=origin >/dev/null 2>&1 || true
jj git fetch >/dev/null 2>&1
if jj --ignore-working-copy --no-pager --color=never log --no-graph \
	-r "$handle@origin" -T 'commit_id' >/dev/null 2>&1; then
	fail 'remote seat bookmark still present after fetch'
fi

# From the primary checkout, jj-tidy must preserve the active merged seat
# bookmark because workmux metadata still records it.
cd "$scratch/repo"
"$JJ_TIDY" >/dev/null 2>"$TMPDIR/tidy-merged.err"
bookmark_exists "$seat" "$handle" || fail 'jj-tidy deleted the active merged seat bookmark'
grep -qF "keeping active workmux seat bookmark: $handle" "$TMPDIR/tidy-merged.err" ||
	fail 'jj-tidy did not report keeping the merged active seat bookmark'
ok 'jj-tidy preserves the active merged seat bookmark before removal'

# Policy sees the merged PR and allows removal while the local bookmark is
# present, and still allows after local bookmark cleanup.
set_gh_state "$handle" '[{"state":"MERGED"}]'
if ! env WM_HANDLE="$handle" WM_WORKTREE_PATH="$seat" "$WMSEAT_POLICY" pre-remove \
	>/dev/null 2>"$TMPDIR/policy.err"; then
	cat "$TMPDIR/policy.err" >&2
	fail 'policy refused a merged seat'
fi
ok 'policy allows removal before bookmark cleanup'
jj bookmark delete "$handle" >/dev/null
if ! env WM_HANDLE="$handle" WM_WORKTREE_PATH="$seat" "$WMSEAT_POLICY" pre-remove \
	>/dev/null 2>"$TMPDIR/policy-clean.err"; then
	cat "$TMPDIR/policy-clean.err" >&2
	fail 'policy refused a merged seat after local bookmark cleanup'
fi
ok 'policy allows removal after local bookmark cleanup'

# Recreate the local bookmark, then remove workmux metadata as workmux remove
# does; the following tidy must drop the merged leftover bookmark.
cd "$seat"
jj bookmark set "$handle" -r @ >/dev/null
(
	cd "$scratch/repo"
	git config --local --remove-section "workmux.worktree.$handle"
)
cd "$scratch/repo"
"$JJ_TIDY" >/dev/null 2>"$TMPDIR/tidy-after.err"
if bookmark_exists "$seat" "$handle"; then
	fail 'jj-tidy kept the merged bookmark after metadata removal'
fi
ok 'jj-tidy cleans the merged seat bookmark after metadata removal'

printf 'workmux seat lifecycle checks passed\n'
