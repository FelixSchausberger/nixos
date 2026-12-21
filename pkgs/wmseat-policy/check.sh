#!/usr/bin/env bash
# Deterministic checks for wmseat-policy pre-remove. Exercises the fail-closed
# PR lookup matrix with a fake gh: handle, recorded workmux PR head metadata
# and @ local bookmarks; MERGED only; empty PR list only with the scratch
# override; malformed metadata and gh output fail closed.
set -euo pipefail

fail() {
	printf 'FAIL: %s\n' "$*" >&2
	exit 1
}

ok() {
	printf 'ok: %s\n' "$*"
}

clear_gh_states() {
	rm -f "$FAKE_GH_STATE"/*.json
}

set_gh_state() { # $1=head, $2=json
	local key
	key="$(printf '%s' "$1" | tr '/.' '__')"
	printf '%s\n' "$2" >"$FAKE_GH_STATE/$key.json"
}

clear_bookmarks() {
	local bm
	for bm in $(jj bookmark list -T 'name ++ "\n"' 2>/dev/null); do
		case "$bm" in main) continue ;; esac
		jj bookmark delete "$bm" >/dev/null 2>&1 || true
	done
}

set_pr_head() { # $1=handle, $2=value
	git config --local "workmux.worktree.$1.pr-head" "$2"
}

clear_pr_head() { # $1=handle
	git config --local --remove-section "workmux.worktree.$1" 2>/dev/null || true
}

run_policy() { # $1=handle, rest=env assignments, prints stderr on failure
	local handle="$1"
	shift
	env WM_HANDLE="$handle" WM_WORKTREE_PATH="$WORKTREE" "$@" \
		"$WMSEAT_POLICY" pre-remove
}

policy_allow() { # $1=label, $2=handle, rest=env assignments
	local label="$1"
	local handle="$2"
	shift 2
	if ! run_policy "$handle" "$@" >/dev/null 2>"$TMPDIR/last.err"; then
		cat "$TMPDIR/last.err" >&2
		fail "$label: expected removal allowed"
	fi
	ok "$label"
}

policy_deny() { # $1=label, $2=handle, rest=env assignments
	local label="$1"
	local handle="$2"
	shift 2
	if run_policy "$handle" "$@" >/dev/null 2>"$TMPDIR/last.err"; then
		fail "$label: expected removal refused"
	fi
	if [ ! -s "$TMPDIR/last.err" ]; then
		fail "$label: refusal emitted no diagnostic"
	fi
	ok "$label"
}

export HOME="$TMPDIR/home"
mkdir -p "$HOME" "$FAKE_GH_STATE"
WORKTREE="$TMPDIR/policy-repo"
mkdir -p "$WORKTREE"
cd "$WORKTREE"
git init -q -b main
git config user.name Test
git config user.email test@example.com
printf 'base\n' >README.md
git add README.md
git commit -qm 'chore: base'
jj git init --colocate >/dev/null
jj config set --repo user.name Test >/dev/null
jj config set --repo user.email test@example.com >/dev/null

# MERGED PR found by the handle candidate.
clear_bookmarks
clear_gh_states
clear_pr_head seat-merged
set_gh_state seat-merged '[{"state":"MERGED"}]'
policy_allow 'merged via handle' seat-merged

# MERGED PR found via a local bookmark on the worktree working copy @
# (pre-post_create seats); no metadata key is present.
clear_bookmarks
clear_gh_states
clear_pr_head legacy-seat
jj bookmark create legacy-pr -r @ >/dev/null
set_gh_state legacy-pr '[{"state":"MERGED"}]'
policy_allow 'merged via @ bookmark' legacy-seat

# MERGED PR found only through the PR head recorded in workmux metadata after
# local bookmarks are gone.
clear_bookmarks
clear_gh_states
clear_pr_head meta-seat
set_gh_state 'feat/recorded-head' '[{"state":"MERGED"}]'
set_pr_head meta-seat 'feat/recorded-head'
: >"$FAKE_GH_LOG"
policy_allow 'merged via recorded PR head metadata' meta-seat
grep -qF 'gh pr list --state all --head=feat/recorded-head --json state' "$FAKE_GH_LOG" ||
	fail 'policy did not query the recorded PR head'

# OPEN and CLOSED refuse, including with the scratch override.
clear_bookmarks
clear_gh_states
set_gh_state seat-open '[{"state":"OPEN"}]'
policy_deny 'open PR refuses' seat-open
policy_deny 'open PR refuses with override' seat-open WMSEAT_ALLOW_REMOVE=1
clear_gh_states
set_gh_state seat-closed '[{"state":"CLOSED"}]'
policy_deny 'closed PR refuses' seat-closed
policy_deny 'closed PR refuses with override' seat-closed WMSEAT_ALLOW_REMOVE=1

# A merged handle plus an open @ bookmark must still refuse: every PR in the
# union is checked.
clear_bookmarks
clear_gh_states
set_gh_state seat-mixed '[{"state":"MERGED"}]'
set_gh_state local-open '[{"state":"OPEN"}]'
jj bookmark create local-open -r @ >/dev/null
policy_deny 'mixed merged and open refuses' seat-mixed
policy_deny 'mixed merged and open refuses with override' seat-mixed WMSEAT_ALLOW_REMOVE=1

# Recorded PR head metadata alone can also refuse.
clear_bookmarks
clear_gh_states
clear_pr_head meta-open
set_gh_state 'feat/open-head' '[{"state":"OPEN"}]'
set_pr_head meta-open 'feat/open-head'
policy_deny 'open recorded PR head refuses' meta-open
clear_pr_head meta-open

# Unknown state and malformed gh output fail closed.
clear_bookmarks
clear_gh_states
set_gh_state seat-weird '[{"state":"WEIRD"}]'
policy_deny 'unknown PR state refuses' seat-weird
policy_deny 'unknown PR state refuses with override' seat-weird WMSEAT_ALLOW_REMOVE=1
clear_gh_states
set_gh_state seat-badjson '['
policy_deny 'malformed gh JSON refuses' seat-badjson
clear_gh_states
set_gh_state seat-object '{"state":"MERGED"}'
policy_deny 'non-array gh output refuses' seat-object
clear_gh_states
set_gh_state seat-nonobject '["MERGED"]'
policy_deny 'non-object gh entry refuses' seat-nonobject

# gh failure refuses even with the scratch override.
clear_bookmarks
clear_gh_states
policy_deny 'gh failure refuses' seat-fail FAKE_GH_FAIL=1
policy_deny 'gh failure refuses with override' seat-fail FAKE_GH_FAIL=1 WMSEAT_ALLOW_REMOVE=1
clear_gh_states
set_gh_state 'feat/fail-head' '[{"state":"MERGED"}]'
jj bookmark create feat/fail-head -r @ >/dev/null
policy_deny 'gh failure for one candidate refuses' seat-fail-head FAKE_GH_FAIL_HEAD=feat/fail-head
clear_bookmarks
clear_pr_head seat-fail-head

# Empty PR union needs the scratch override.
clear_bookmarks
clear_gh_states
clear_pr_head seat-empty
policy_deny 'empty PR list refuses' seat-empty
policy_allow 'empty PR list allows scratch override' seat-empty WMSEAT_ALLOW_REMOVE=1

# Malformed or reserved recorded metadata fails closed even if the handle's PR
# is merged.
clear_bookmarks
clear_gh_states
set_gh_state seat-badmeta '[{"state":"MERGED"}]'
set_pr_head seat-badmeta 'bad head'
policy_deny 'whitespace PR head metadata refuses' seat-badmeta
policy_deny 'whitespace PR head metadata refuses with override' seat-badmeta WMSEAT_ALLOW_REMOVE=1
set_pr_head seat-badmeta ''
policy_deny 'empty PR head metadata refuses' seat-badmeta
set_pr_head seat-badmeta 'main'
policy_deny 'reserved PR head metadata refuses' seat-badmeta
clear_pr_head seat-badmeta

# Missing worktree and unreadable git metadata fail closed.
clear_gh_states
set_gh_state seat-missing '[{"state":"MERGED"}]'
if env WM_HANDLE=seat-missing WM_WORKTREE_PATH="$TMPDIR/missing" \
	"$WMSEAT_POLICY" pre-remove >/dev/null 2>&1; then
	fail 'missing worktree expected refusal'
fi
ok 'missing worktree refuses'
mkdir -p "$TMPDIR/not-git"
if env WM_HANDLE=seat-missing WM_WORKTREE_PATH="$TMPDIR/not-git" \
	"$WMSEAT_POLICY" pre-remove >/dev/null 2>&1; then
	fail 'unreadable workmux metadata expected refusal'
fi
if env WM_HANDLE=seat-missing WM_WORKTREE_PATH="$TMPDIR/not-git" \
	WMSEAT_ALLOW_REMOVE=1 "$WMSEAT_POLICY" pre-remove >/dev/null 2>&1; then
	fail 'unreadable workmux metadata expected refusal with override'
fi
ok 'unreadable workmux metadata refuses'

printf 'wmseat-policy checks passed\n'
