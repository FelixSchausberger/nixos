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
"api get /api/session/ses_orchestrator") printf '{"data":{"title":"o: plan the worker fleet with a long name"}}\n' ;;
"api get /api/session/ses_other") printf '{"data":{"title":"o: other plan"}}\n' ;;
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
grep -qx 'task=task-a' "$owner_a" || fail "owner marker has the wrong task"
grep -qx "report=$report" "$owner_a" || fail "owner marker has the wrong report"
grep -qx 'orchestrator=ses_orchestrator' "$owner_a" || fail "owner marker has the wrong orchestrator"
sid_a="$(sed -n 's/^session=//p' "$owner_a")"
[ "$sid_a" = "ses_test1" ] || fail "first session id is not the stub's"

# The session title carries the worker role prefix and names the orchestrator
# after the task, shortened to one line with the orchestrator's own `o: `
# prefix stripped; the metadata and the workspace slug stay task-only.
grep -qE '"title": *"w: task-a · plan the worker fleet wi"' "$OPENCODE_STUB_LOG" ||
	fail "spawn did not prefix and title the worker with its orchestrator"
grep -qE '"task": *"task-a"' "$OPENCODE_STUB_LOG" || fail "spawn changed the task metadata"
grep -qE '"workspace": *"task-a"' "$OPENCODE_STUB_LOG" || fail "spawn changed the workspace metadata"
[ "$(jj --ignore-working-copy log --no-graph -r task-a@ -T 'description.first_line()')" = "task-a: started from main@origin" ] ||
	fail "spawn changed the task-only workspace description"

sqlite3 "$OPENCODE_DB" "insert into session_v2 values ('$sid_a', '$JJSEAT_BASE/ws-task-a', 'worker', null, 0, null);"

"$jjseat" spawn task-b --brief "$brief" >/dev/null
owner_b="$JJSEAT_BASE/task-b.owner"
sid_b="$(sed -n 's/^session=//p' "$owner_b")"
[ "$sid_b" = "ses_test2" ] || fail "second session id is not the stub's"
sqlite3 "$OPENCODE_DB" "insert into session_v2 values ('$sid_b', '$JJSEAT_BASE/ws-task-b', 'worker', null, 0, null);"

# Two live seats under one orchestrator fill its cap; the refusal names the
# per-orchestrator limit, not the global one.
if out="$("$jjseat" spawn task-c --brief "$brief" 2>&1)"; then
	fail "spawn over the per-orchestrator limit succeeded"
fi
case "$out" in
*"from this orchestrator"*) ;;
*) fail "the per-orchestrator refusal does not name the limit: $out" ;;
esac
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

# --orchestrator narrows the listing to the workers one orchestrator owns,
# before any jj or gh lookup; a manual seat matches no orchestrator.
printf '%s' "$workers" | jq -e '[.[] | select(.orchestrator == "ses_orchestrator")] | length == 2' >/dev/null ||
	fail "workers did not report the orchestrator on both seats"
printf '%s' "$("$jjseat" workers --json --orchestrator ses_orchestrator)" | jq -e 'length == 2' >/dev/null ||
	fail "workers --orchestrator did not keep its own seats"
printf '%s' "$("$jjseat" workers --json --orchestrator ses_other)" | jq -e 'length == 0' >/dev/null ||
	fail "workers --orchestrator listed another orchestrator's seats"
"$jjseat" workers --short --orchestrator ses_orchestrator | head -1 | grep -qx '#workers 2' ||
	fail "workers --short --orchestrator did not declare two seats"
if "$jjseat" workers --orchestrator not-a-session >/dev/null 2>&1; then
	fail "workers accepted an invalid orchestrator id"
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

# Caps. The per-orchestrator cap counts only its own live owner markers; the
# global cap stays the host backstop, and a manual seat (no orchestrator)
# counts against it only.
if JJSEAT_MAX_PER_ORCHESTRATOR=lots "$jjseat" spawn cap-a --brief "$brief" >/dev/null 2>&1; then
	fail "spawn accepted a non-numeric per-orchestrator cap"
fi
for ws in cap-a cap-b; do
	"$jjseat" spawn "$ws" --brief "$brief" --report "$TMPDIR/$ws.report" >/dev/null ||
		fail "spawn $ws failed"
done
if out="$(JJSEAT_MAX_WORKERS=8 "$jjseat" spawn cap-c --brief "$brief" 2>&1)"; then
	fail "spawn over the per-orchestrator cap succeeded"
fi
case "$out" in
*"from this orchestrator"*) ;;
*) fail "the per-orchestrator refusal does not name the cap: $out" ;;
esac
if out="$(JJSEAT_MAX_WORKERS=2 JJSEAT_MAX_PER_ORCHESTRATOR=8 "$jjseat" spawn cap-c --brief "$brief" 2>&1)"; then
	fail "spawn over the global cap succeeded"
fi
case "$out" in
*"from this orchestrator"*) fail "the global refusal used the per-orchestrator message: $out" ;;
*"live workers"*) ;;
*) fail "the global refusal does not name the cap: $out" ;;
esac
[ ! -e "$JJSEAT_BASE/ws-cap-c" ] || fail "a refused spawn created a workspace with its own orchestrator"
OPENCODE_SESSION_ID=ses_other JJSEAT_MAX_WORKERS=8 "$jjseat" spawn cap-c --brief "$brief" --report "$TMPDIR/cap-c.report" >/dev/null ||
	fail "spawn under a second orchestrator was refused by the first one's cap"
grep -qx 'orchestrator=ses_other' "$JJSEAT_BASE/cap-c.owner" || fail "spawn recorded the wrong orchestrator"
grep -qE '"title": *"w: cap-c · other plan"' "$OPENCODE_STUB_LOG" ||
	fail "spawn did not read the second orchestrator's title"
OPENCODE_SESSION_ID=ses_other JJSEAT_MAX_WORKERS=8 "$jjseat" spawn cap-d --brief "$brief" --report "$TMPDIR/cap-d.report" >/dev/null ||
	fail "the second spawn under a second orchestrator was refused"
printf '%s' "$("$jjseat" workers --json --orchestrator ses_other)" | jq -e '[.[].workspace] | sort == ["cap-c", "cap-d"]' >/dev/null ||
	fail "workers --orchestrator did not list the second orchestrator's seats"
if out="$(OPENCODE_SESSION_ID=ses_other JJSEAT_MAX_WORKERS=8 "$jjseat" spawn cap-e --brief "$brief" 2>&1)"; then
	fail "spawn over the second orchestrator's cap succeeded"
fi
case "$out" in
*"from this orchestrator"*) ;;
*) fail "the second orchestrator's refusal does not name the cap: $out" ;;
esac
[ ! -e "$JJSEAT_BASE/ws-cap-e" ] || fail "spawn over the second orchestrator's cap created a workspace"

printf 'jjseat spawn test passed\n'
