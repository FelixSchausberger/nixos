#!/usr/bin/env bash
# Safety matrix for the shipped jjseat gc/done/open/spawn paths. Isolated
# HOME/XDG/base/DB; the test never touches a live seat or the live server.
set -euo pipefail

fail() {
	printf 'FAIL: %s\n' "$*" >&2
	exit 1
}
pass() { printf 'ok: %s\n' "$*"; }

jjseat="${JJSEAT_TEST_BIN:?JJSEAT_TEST_BIN is required}"

export HOME="$TMPDIR/home"
export XDG_STATE_HOME="$TMPDIR/state"
export XDG_DATA_HOME="$TMPDIR/data"
export XDG_CACHE_HOME="$TMPDIR/cache"
export JJSEAT_BASE="$TMPDIR/seats"
export OPENCODE_DB="$TMPDIR/opencode.db"
export OPENCODE_SESSION_ID=ses_orchestrator
export OPENCODE_STUB_LOG="$TMPDIR/opencode.log"
# The matrix creates many owner markers under one orchestrator to exercise the
# gc/done/open decisions, so both spawn caps are raised out of the way.
export JJSEAT_MAX_WORKERS=10
export JJSEAT_MAX_PER_ORCHESTRATOR=10
export JJ_USER="Test"
export JJ_EMAIL="test@example.com"
export JJ_CONFIG="$TMPDIR/jjconfig.toml"
mkdir -p "$HOME" "$XDG_STATE_HOME" "$XDG_DATA_HOME" "$XDG_CACHE_HOME" "$JJSEAT_BASE" "$TMPDIR/bin" "$TMPDIR/nopath"
: >"$JJ_CONFIG"
: >"$OPENCODE_STUB_LOG"

bash_bin="$(command -v bash)"
{
	printf '#!%s\n' "$bash_bin"
	cat <<'STUB'
set -euo pipefail
printf '%s\n' "$*" >>"$OPENCODE_STUB_LOG"
case "$*" in
"api get /api/info") printf '{}\n' ;;
"api post /api/session -d "*)
	if [ -f "$TMPDIR/fail-session" ]; then exit 1; fi
	printf '{"data":{"id":"ses_stub1"}}\n'
	;;
"api post /api/session/"*"/prompt -d "*) printf '{}\n' ;;
*) printf '{}\n' ;;
esac
STUB
} >"$TMPDIR/bin/opencode"
{
	printf '#!%s\n' "$bash_bin"
	printf 'printf "opencode2 stub\\n"\n'
} >"$TMPDIR/bin/opencode2"
chmod +x "$TMPDIR/bin/opencode" "$TMPDIR/bin/opencode2"
export PATH="$TMPDIR/bin:$PATH"

git init --bare -q "$TMPDIR/remote.git"
mkdir -p "$TMPDIR/repo"
cd "$TMPDIR/repo"
jj git init >/dev/null
printf 'one\n' >file
jj describe -m "initial" >/dev/null
jj bookmark create main >/dev/null
jj git remote add origin "$TMPDIR/remote.git"
jj git push --bookmark main >/dev/null
jj git fetch >/dev/null

"${SQLITE_BIN:-sqlite3}" "$OPENCODE_DB" 'create table session_v2 (id text primary key, directory text not null, agent text, time_archived integer, time_updated integer, idle_outcome text);'

now_ms=$(($(date +%s) * 1000))
old_ms=$((($(date +%s) - 8 * 86400) * 1000))

add_ws() {
	local name="$1" desc="${2:-$1: started from main@origin}"
	jj workspace add "$JJSEAT_BASE/ws-$name" --name "$name" -r main@origin -m "$desc" --no-colocate >/dev/null
}
write_owner() {
	local name="$1" sid="$2" orch="${3:-ses_orchestrator}"
	printf 'session=%s\norchestrator=%s\ntask=%s\nworkspace=%s\nbrief=%s\nreport=%s\ndir=%s\ncreated=%s\n' \
		"$sid" "$orch" "$name" "$name" "$TMPDIR/brief.md" "$TMPDIR/report.md" "$JJSEAT_BASE/ws-$name" "$(date +%s)" \
		>"$JJSEAT_BASE/$name.owner"
}
ins_session() {
	local id="$1" dir="$2" archived="$3" updated="$4"
	"${SQLITE_BIN:-sqlite3}" "$OPENCODE_DB" "insert or replace into session_v2 values ('$id', '$dir', 'worker', $archived, $updated, null);"
}
expect_contains() {
	local desc="$1" haystack="$2" needle="$3"
	grep -Fq "$needle" <<<"$haystack" || fail "$desc (missing: $needle)"
	pass "$desc"
}
expect_absent() {
	local desc="$1" path="$2"
	[ ! -e "$path" ] || fail "$desc (still exists: $path)"
	pass "$desc"
}
expect_present() {
	local desc="$1" path="$2"
	[ -e "$path" ] || fail "$desc (missing: $path)"
	pass "$desc"
}
expect_registered() {
	local desc="$1" name="$2"
	jj workspace list -T 'name ++ "\n"' | grep -qx "$name" || fail "$desc"
	pass "$desc"
}
expect_unregistered() {
	local desc="$1" name="$2"
	if jj workspace list -T 'name ++ "\n"' | grep -qx "$name"; then fail "$desc"; fi
	pass "$desc"
}

# ---------------------------------------------------- missing directory safety
add_ws gone
cp -a "$JJSEAT_BASE/ws-gone" "$TMPDIR/gone-copy"
mv "$JJSEAT_BASE/ws-gone" "$TMPDIR/gone-moved"
out="$("$jjseat" gc --dry-run 2>&1)"
expect_contains "missing directory is kept by default" "$out" "keeping 'gone' (directory missing; pass --force"
out="$("$jjseat" gc 2>&1)"
expect_contains "live gc keeps a missing directory by default" "$out" "keeping 'gone' (directory missing; pass --force"
expect_registered "the missing-directory seat stays registered" gone
mv "$TMPDIR/gone-moved" "$JJSEAT_BASE/ws-gone"

add_ws forced
mv "$JJSEAT_BASE/ws-forced" "$TMPDIR/forced-moved"
out="$("$jjseat" gc --dry-run --force 2>&1)"
expect_contains "forced dry-run reports the removal" "$out" "would forget 'forced' (directory missing)"
out="$("$jjseat" gc --force 2>&1)"
expect_contains "forced gc removes the missing-directory seat" "$out" "forgot 'forced' (directory missing; forced)"
expect_unregistered "the forced missing-directory seat is forgotten" forced
mv "$TMPDIR/forced-moved" "$JJSEAT_BASE/ws-forced"
expect_unregistered "a restored directory does not rejoin after a forced forget" forced

add_ws parklost
printf 'external wait\n%s\n' "$(date +%s)" >"$JJSEAT_BASE/parklost.wait"
mv "$JJSEAT_BASE/ws-parklost" "$TMPDIR/parklost-moved"
out="$("$jjseat" gc --force 2>&1)"
expect_contains "a parked missing-directory seat is kept even with --force" "$out" "keeping 'parklost' (parked; directory missing)"
expect_registered "the parked missing-directory seat stays registered" parklost
mv "$TMPDIR/parklost-moved" "$JJSEAT_BASE/ws-parklost"

add_ws ownerlost
write_owner ownerlost ses_owner_lost
ins_session ses_owner_lost "$JJSEAT_BASE/ws-ownerlost" null "$now_ms"
mv "$JJSEAT_BASE/ws-ownerlost" "$TMPDIR/ownerlost-moved"
out="$("$jjseat" gc --force 2>&1)"
expect_contains "an unarchived owner keeps a missing-directory seat" "$out" "keeping 'ownerlost' (owner session unarchived; directory missing)"
expect_registered "the owner-held missing-directory seat stays registered" ownerlost
mv "$TMPDIR/ownerlost-moved" "$JJSEAT_BASE/ws-ownerlost"

add_ws dirty
(
	cd "$JJSEAT_BASE/ws-dirty"
	printf 'change\n' >file2
	jj describe -m "dirty: unpushed work" >/dev/null
)
mv "$JJSEAT_BASE/ws-dirty" "$TMPDIR/dirty-moved"
out="$("$jjseat" gc --force 2>&1)"
expect_contains "unpushed work keeps a missing-directory seat" "$out" "keeping 'dirty' (unpushed; directory missing)"
mv "$TMPDIR/dirty-moved" "$JJSEAT_BASE/ws-dirty"

add_ws envgone
mv "$JJSEAT_BASE/ws-envgone" "$TMPDIR/envgone-moved"
out="$(JJSEAT_GC_MISSING=remove "$jjseat" gc 2>&1)"
expect_contains "JJSEAT_GC_MISSING=remove opts into removal" "$out" "forgot 'envgone' (directory missing; forced)"
expect_unregistered "the env-opted missing-directory seat is forgotten" envgone
mv "$TMPDIR/envgone-moved" "$JJSEAT_BASE/ws-envgone"

# ---------------------------------------------------- done-marker session hold
add_ws donex
write_owner donex ses_done_owner
# shellcheck disable=SC1010 # "done" is the jjseat subcommand here.
"$jjseat" done --mark donex >/dev/null
ins_session ses_recent "$JJSEAT_BASE/ws-donex" null "$now_ms"
out="$("$jjseat" gc 2>&1)"
expect_contains "a recent session keeps a done-marker seat" "$out" "keeping 'donex' (recent session)"
"${SQLITE_BIN:-sqlite3}" "$OPENCODE_DB" "update session_v2 set time_updated = $old_ms where id = 'ses_recent';"
out="$("$jjseat" gc 2>&1)"
expect_contains "recent activity keeps a done-marker seat" "$out" "keeping 'donex' (recent activity)"
find "$JJSEAT_BASE/ws-donex" -exec touch -d '3 days ago' {} + 2>/dev/null || true
"${SQLITE_BIN:-sqlite3}" "$OPENCODE_DB" "delete from session_v2 where id = 'ses_recent';"
out="$("$jjseat" gc 2>&1)"
expect_contains "a done-marker seat is removed once sessions and activity age out" "$out" "forgot 'donex' (done marker, no live process)"
expect_absent "the done marker is removed with the seat" "$JJSEAT_BASE/donex.done"

# ---------------------------------------------------- unarchived owner hold
add_ws ownerx
write_owner ownerx ses_owner_old
ins_session ses_owner_old "$JJSEAT_BASE/ws-ownerx" null "$old_ms"
find "$JJSEAT_BASE/ws-ownerx" -exec touch -d '3 days ago' {} + 2>/dev/null || true
out="$("$jjseat" gc 2>&1)"
expect_contains "an old unarchived owner keeps the seat" "$out" "keeping 'ownerx' (owner session unarchived)"
expect_present "the unarchived owner marker is kept" "$JJSEAT_BASE/ownerx.owner"
"${SQLITE_BIN:-sqlite3}" "$OPENCODE_DB" "update session_v2 set time_archived = 1 where id = 'ses_owner_old';"
out="$("$jjseat" gc 2>&1)"
expect_contains "an archived owner releases the seat" "$out" "forgot 'ownerx' (empty)"
expect_absent "the archived owner marker is removed with the seat" "$JJSEAT_BASE/ownerx.owner"

# ---------------------------------------------------- open done-marker ordering
add_ws openx
printf 'done\nempty\nopenx: started from main@origin\n' >"$JJSEAT_BASE/openx.done"
out="$("$jjseat" open --no-exec openx 2>&1)"
expect_contains "open --no-exec prints the directory" "$out" "$JJSEAT_BASE/ws-openx"
expect_present "open --no-exec keeps the done marker" "$JJSEAT_BASE/openx.done"

add_ws failexec
printf 'done\nempty\nfailexec: started from main@origin\n' >"$JJSEAT_BASE/failexec.done"
if PATH="$TMPDIR/nopath" "$jjseat" open failexec >"$TMPDIR/failexec.out" 2>&1; then
	fail "open succeeded without opencode2"
fi
grep -q 'opencode2 is not on PATH' "$TMPDIR/failexec.out" || fail "open did not name the missing opencode2"
pass "open refuses to start without opencode2"
expect_present "a missing opencode2 keeps the done marker" "$JJSEAT_BASE/failexec.done"

add_ws openok
printf 'done\nempty\nopenok: started from main@origin\n' >"$JJSEAT_BASE/openok.done"
PATH="$TMPDIR/bin:$PATH" "$jjseat" open openok >/dev/null 2>&1 || fail "open failed with the opencode2 stub"
expect_absent "a started TUI clears the done marker" "$JJSEAT_BASE/openok.done"

add_ws failbin
printf 'done\nempty\nfailbin: started from main@origin\n' >"$JJSEAT_BASE/failbin.done"
mkdir -p "$TMPDIR/failbin"
{
	printf '#!%s\n' "$bash_bin"
	printf 'exit 1\n'
} >"$TMPDIR/failbin/opencode2"
chmod +x "$TMPDIR/failbin/opencode2"
if PATH="$TMPDIR/failbin:$PATH" "$jjseat" open failbin >"$TMPDIR/failbin.out" 2>&1; then
	fail "open succeeded with a failing opencode2"
fi
pass "open fails when opencode2 exits non-zero"
expect_present "a failing opencode2 keeps the done marker" "$JJSEAT_BASE/failbin.done"

# ---------------------------------------------------- marker cleanup and ownership
add_ws cleanx
printf 'wait\n%s\n' "$(date +%s)" >"$JJSEAT_BASE/cleanx.wait"
write_owner cleanx ses_clean
# shellcheck disable=SC1010 # "done" is the jjseat subcommand here.
"$jjseat" done --mark cleanx >/dev/null
expect_absent "done --mark clears the owner marker" "$JJSEAT_BASE/cleanx.owner"
expect_absent "done --mark clears the wait marker" "$JJSEAT_BASE/cleanx.wait"
expect_present "done --mark writes the done marker" "$JJSEAT_BASE/cleanx.done"
find "$JJSEAT_BASE/ws-cleanx" -exec touch -d '3 days ago' {} + 2>/dev/null || true
"$jjseat" gc >/dev/null 2>&1
expect_absent "gc removes the done marker with the reclaimed seat" "$JJSEAT_BASE/cleanx.done"

add_ws rmx
write_owner rmx ses_rm
printf 'wait\n%s\n' "$(date +%s)" >"$JJSEAT_BASE/rmx.wait"
printf 'done\nempty\n' >"$JJSEAT_BASE/rmx.done"
"$jjseat" rm --force rmx >/dev/null
expect_absent "rm clears the owner marker" "$JJSEAT_BASE/rmx.owner"
expect_absent "rm clears the wait marker" "$JJSEAT_BASE/rmx.wait"
expect_absent "rm clears the done marker" "$JJSEAT_BASE/rmx.done"
expect_absent "rm moves the directory away" "$JJSEAT_BASE/ws-rmx"

add_ws owned
write_owner owned ses_owned_orch
# shellcheck disable=SC1010 # "done" is the jjseat subcommand here.
if OPENCODE_SESSION_ID=ses_worker "$jjseat" done --mark owned >/dev/null 2>&1; then
	fail "a worker marked another seat done"
fi
pass "a worker cannot mark another owner's seat done"
expect_present "the refused mark keeps the owner marker" "$JJSEAT_BASE/owned.owner"
# shellcheck disable=SC1010 # "done" is the jjseat subcommand here.
if "$jjseat" done --mark --force owned >/dev/null 2>&1; then
	fail "done --mark accepted --force"
fi
pass "done --mark refuses --force"
# shellcheck disable=SC1010 # "done" is the jjseat subcommand here.
"$jjseat" done --mark owned >/dev/null || fail "the orchestrator could not mark its seat done"
expect_absent "the orchestrator mark clears its owner marker" "$JJSEAT_BASE/owned.owner"
expect_present "the orchestrator mark writes the done marker" "$JJSEAT_BASE/owned.done"

add_ws ownseat
write_owner ownseat ses_ownseat_orch ses_other
(
	cd "$JJSEAT_BASE/ws-ownseat"
	# shellcheck disable=SC1010 # "done" is the jjseat subcommand here.
	"$jjseat" done --mark >/dev/null
) || fail "a worker could not mark its own current seat done"
expect_present "a worker's own-seat mark writes the done marker" "$JJSEAT_BASE/ownseat.done"

# ---------------------------------------------------- open owner states
add_ws ownerlive
write_owner ownerlive ses_live
ins_session ses_live "$JJSEAT_BASE/ws-ownerlive" null "$now_ms"
if "$jjseat" open --no-exec ownerlive >/dev/null 2>&1; then
	fail "open accepted an unarchived owner"
fi
pass "open refuses an unarchived owner"
expect_present "the unarchived owner marker is kept" "$JJSEAT_BASE/ownerlive.owner"

add_ws ownerarch
write_owner ownerarch ses_arch
ins_session ses_arch "$JJSEAT_BASE/ws-ownerarch" 1 "$now_ms"
"$jjseat" open --no-exec ownerarch >/dev/null || fail "open refused an archived owner"
expect_absent "open clears an archived owner marker" "$JJSEAT_BASE/ownerarch.owner"

add_ws ownerunknown
write_owner ownerunknown ses_missing
if "$jjseat" open --no-exec ownerunknown >/dev/null 2>&1; then
	fail "open accepted an unknown owner state"
fi
pass "open refuses an unknown owner state"
expect_present "the unknown owner marker is kept" "$JJSEAT_BASE/ownerunknown.owner"

# ---------------------------------------------------- failed spawn leaves the seat
printf 'task\n' >"$TMPDIR/brief.md"
: >"$TMPDIR/fail-session"
if "$jjseat" spawn task-x --brief "$TMPDIR/brief.md" >"$TMPDIR/spawn.out" 2>&1; then
	fail "spawn succeeded despite the failing session"
fi
grep -q 'workspace created at' "$TMPDIR/spawn.out" || fail "spawn did not report the created workspace"
pass "a failed session creation fails spawn"
expect_present "the failed seat directory stays inspectable" "$JJSEAT_BASE/ws-task-x"
expect_registered "the failed seat stays registered" task-x
expect_absent "the failed seat has no owner marker" "$JJSEAT_BASE/task-x.owner"
rm -f "$TMPDIR/fail-session"

printf 'jjseat safety test passed\n'
