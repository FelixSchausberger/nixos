#!/usr/bin/env bash
set -euo pipefail

fail() {
	printf 'FAIL: %s\n' "$*" >&2
	exit 1
}

jjseat="${JJSEAT_TEST_BIN:?JJSEAT_TEST_BIN is required}"

export HOME="$TMPDIR/home"
export XDG_STATE_HOME="$TMPDIR/state"
export XDG_DATA_HOME="$TMPDIR/data"
export XDG_CACHE_HOME="$TMPDIR/cache"
export JJSEAT_BASE="$TMPDIR/seats"
export OPENCODE_DB="$TMPDIR/opencode.db"
export OPENCODE_SESSION_ID="ses_orchestrator"
export OPENCODE_STUB_LOG="$TMPDIR/opencode.log"
export JJ_USER="Test"
export JJ_EMAIL="test@example.com"
mkdir -p "$HOME" "$XDG_STATE_HOME" "$XDG_DATA_HOME" "$XDG_CACHE_HOME" "$TMPDIR/bin"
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
	count_file="$TMPDIR/opencode.count"
	n=0
	if [ -f "$count_file" ]; then read -r n <"$count_file"; fi
	n=$((n + 1))
	printf '%s\n' "$n" >"$count_file"
	printf '{"data":{"id":"ses_test%s"}}\n' "$n"
	;;
"api post /api/session/"*"/prompt -d "*) printf '{}\n' ;;
*) printf '{}\n' ;;
esac
STUB
} >"$TMPDIR/bin/opencode"
chmod +x "$TMPDIR/bin/opencode"
export PATH="$TMPDIR/bin:$PATH"

git init --bare "$TMPDIR/remote.git" >/dev/null
mkdir -p "$TMPDIR/repo"
cd "$TMPDIR/repo"
jj git init >/dev/null
printf 'one\n' >file
jj describe -m "initial" >/dev/null
jj bookmark create main >/dev/null
jj git remote add origin "$TMPDIR/remote.git"
jj git push --bookmark main >/dev/null
jj git fetch >/dev/null

primary="$("$jjseat" primary)"
[ "$primary" = "$(realpath -m "$TMPDIR/repo")" ] || fail "primary did not resolve to the scratch repo"

sqlite3 "$OPENCODE_DB" 'create table session_v2 (id text primary key, directory text not null, agent text, time_archived integer, time_updated integer, idle_outcome text);'
# The orchestrator is the other end of a review-pane decision and a completion
# report; both read it from the owner marker and refuse an archived session.
sqlite3 "$OPENCODE_DB" "insert into session_v2 values ('ses_orchestrator', '$TMPDIR/repo', 'orchestrator', null, 0, null);"

brief="$TMPDIR/brief.md"
printf 'task\n' >"$brief"
report="$TMPDIR/report-a.md"

"$jjseat" spawn task-a --brief "$brief" --report "$report" >/dev/null
owner_a="$JJSEAT_BASE/task-a.owner"
[ -f "$owner_a" ] || fail "spawn did not write the owner marker"
grep -qx 'workspace=task-a' "$owner_a" || fail "owner marker has the wrong workspace"
grep -qx "report=$report" "$owner_a" || fail "owner marker has the wrong report"
grep -qx 'orchestrator=ses_orchestrator' "$owner_a" || fail "owner marker has the wrong orchestrator"
sid_a="$(sed -n 's/^session=//p' "$owner_a")"
[ "$sid_a" = "ses_test1" ] || fail "first session id is not the stub's"

sqlite3 "$OPENCODE_DB" "insert into session_v2 values ('$sid_a', '$JJSEAT_BASE/ws-task-a', 'worker', null, 0, null);"

"$jjseat" spawn task-b --brief "$brief" >/dev/null
owner_b="$JJSEAT_BASE/task-b.owner"
sid_b="$(sed -n 's/^session=//p' "$owner_b")"
[ "$sid_b" = "ses_test2" ] || fail "second session id is not the stub's"
sqlite3 "$OPENCODE_DB" "insert into session_v2 values ('$sid_b', '$JJSEAT_BASE/ws-task-b', 'worker', null, 0, null);"

if "$jjseat" spawn task-c --brief "$brief" >/dev/null 2>&1; then
	fail "spawn over the worker limit succeeded"
fi
[ ! -e "$JJSEAT_BASE/ws-task-c" ] || fail "spawn over the limit created a workspace"

workers="$("$jjseat" workers --json)"
printf '%s' "$workers" | jq -e 'length == 2' >/dev/null || fail "workers did not list two seats"
printf '%s' "$workers" | jq -e '.[] | select(.workspace == "task-a") | .agent == "worker" and .state == "empty" and .outcome == "active"' >/dev/null ||
	fail "workers did not report the first seat"

# --short is the terminal-safe listing the Rex picker reads: a declared count
# and one space-separated record per worker, so a wrapped line is detectable.
short="$("$jjseat" workers --short)"
printf '%s\n' "$short" | head -1 | grep -qx '#workers 2' || fail "workers --short did not declare two seats"
printf '%s\n' "$short" | grep -qx 'task-a empty active' || fail "workers --short is missing task-a"
printf '%s\n' "$short" | grep -qx 'task-b empty active' || fail "workers --short is missing task-b"
if "$jjseat" workers --short --json >/dev/null 2>&1; then
	fail "workers accepted --short together with --json"
fi

if "$jjseat" open --no-exec task-a >/dev/null 2>&1; then
	fail "open accepted a live owner"
fi
sqlite3 "$OPENCODE_DB" "update session_v2 set time_archived = 1 where id = '$sid_a';"
"$jjseat" open --no-exec task-a >/dev/null || fail "open refused an archived owner"
[ ! -f "$owner_a" ] || fail "open did not clear the stale owner marker"

"$jjseat" tell task-b "land it" >/dev/null || fail "tell failed"
grep -q "api post /api/session/$sid_b/prompt" "$OPENCODE_STUB_LOG" || fail "tell did not queue a prompt"

# tell-orchestrator and report wake the orchestrator named in the owner marker
# and leave the seat alone. A dry run prints the target without posting.
: >"$OPENCODE_STUB_LOG"
"$jjseat" tell-orchestrator --dry-run task-b "land it" >/dev/null || fail "tell-orchestrator --dry-run failed"
if "$jjseat" report task-b >/dev/null 2>&1; then
	fail "report accepted a missing report file"
fi
printf 'merged\n' >"$JJSEAT_BASE/task-b.report"
"$jjseat" report --dry-run task-b "merged" >/dev/null || fail "report --dry-run failed"
if grep -q 'ses_orchestrator' "$OPENCODE_STUB_LOG"; then
	fail "a dry run posted to the orchestrator"
fi
"$jjseat" tell-orchestrator task-b "land it" >/dev/null || fail "tell-orchestrator failed"
"$jjseat" report task-b "merged" >/dev/null || fail "report failed"
[ "$(grep -c 'api post /api/session/ses_orchestrator/prompt' "$OPENCODE_STUB_LOG")" = 2 ] ||
	fail "tell-orchestrator or report did not post to the orchestrator"
[ -f "$owner_b" ] || fail "report removed the owner marker"
[ ! -f "$JJSEAT_BASE/task-b.done" ] || fail "report marked the seat done"

if "$jjseat" tell-orchestrator no-such-ws "hi" >/dev/null 2>&1; then
	fail "tell-orchestrator accepted a missing owner marker"
fi
if "$jjseat" tell-orchestrator bad/name "hi" >/dev/null 2>&1; then
	fail "tell-orchestrator accepted an invalid workspace name"
fi
printf 'session=%s\norchestrator=\nreport=%s\n' "$sid_a" "$TMPDIR/report-a.md" >"$owner_a"
printf 'merged\n' >"$TMPDIR/report-a.md"
if "$jjseat" report task-a >/dev/null 2>&1; then
	fail "report accepted an owner marker without an orchestrator"
fi
rm -f "$owner_a"

sqlite3 "$OPENCODE_DB" "update session_v2 set time_archived = 1 where id = 'ses_orchestrator';"
if "$jjseat" tell-orchestrator task-b "land it" >/dev/null 2>&1; then
	fail "tell-orchestrator posted to an archived orchestrator"
fi
if "$jjseat" report task-b >/dev/null 2>&1; then
	fail "report posted to an archived orchestrator"
fi
sqlite3 "$OPENCODE_DB" "update session_v2 set time_archived = null where id = 'ses_orchestrator';"

"$jjseat" wait --dir "$JJSEAT_BASE/ws-task-b" "follow-up" >/dev/null || fail "wait failed"
[ -f "$JJSEAT_BASE/task-b.wait" ] || fail "wait did not write its marker"

# shellcheck disable=SC1010 # "done" is the jjseat subcommand here.
"$jjseat" done --mark task-b >/dev/null || fail "done --mark failed"
[ -f "$JJSEAT_BASE/task-b.done" ] || fail "done did not write its marker"
[ ! -f "$owner_b" ] || fail "done did not clear the owner marker"
[ ! -f "$JJSEAT_BASE/task-b.wait" ] || fail "done did not clear the wait marker"

{
	printf '#!%s\n' "$bash_bin"
	cat <<'DUMMY'
while :; do sleep 1; done
DUMMY
} >"$TMPDIR/bin/opencode-dummy"
chmod +x "$TMPDIR/bin/opencode-dummy"
"$TMPDIR/bin/opencode-dummy" &
dummy=$!
trap 'kill "$dummy" 2>/dev/null || true' EXIT
mkdir -p "$XDG_STATE_HOME/opencode/rex-seat"
printf 'block:test\n' >"$XDG_STATE_HOME/opencode/rex-seat/$OPENCODE_SESSION_ID.$dummy"
block="$("$jjseat" block)" || fail "block failed"
[ "$block" = "block:test" ] || fail "block returned '$block'"

printf 'jjseat spawn test passed\n'
