#!/usr/bin/env bash
# Consumer contract for the pinned rookery input.
#
# The project's own board test owns the classifier. This check pins only what
# this repository reads from the binary: the eight-field `ls --counts` order,
# the board headings, the wait/go marker round trip, gc's refusal to reclaim
# unpushed work, and the fields `rookery seat --json` returns to the lead/worker
# protocol. Runs against a throwaway jj repository with a local git origin.
set -euo pipefail

fail() {
	printf 'FAIL: %s\n' "$*" >&2
	exit 1
}

command -v rookery >/dev/null 2>&1 || fail "rookery not on PATH"
command -v jj >/dev/null 2>&1 || fail "jj not on PATH"
command -v sqlite3 >/dev/null 2>&1 || fail "sqlite3 not on PATH"
command -v jq >/dev/null 2>&1 || fail "jq not on PATH"

work=$(mktemp -d)
trap 'chmod -R u+w "$work" 2>/dev/null; rm -rf "$work"' EXIT
export HOME="$work/home"
export XDG_CACHE_HOME="$work/cache"
export XDG_DATA_HOME="$work/data"
export XDG_STATE_HOME="$work/state"
export ROOKERY_BASE="$work/base"
export ROOKERY_WS_PREFIX="nixos-ws-"
mkdir -p "$HOME" "$XDG_CACHE_HOME" "$XDG_DATA_HOME" "$XDG_STATE_HOME" "$ROOKERY_BASE"

git init -q "$work/origin"
(
	cd "$work/origin"
	echo base >file.txt
	git add file.txt
	git -c user.name=t -c user.email=t@t commit -q -m base
	git branch -M main
)

mkdir "$work/repo"
cd "$work/repo"
jj git init --colocate . >/dev/null 2>&1
jj config set --repo user.name "rookery contract" >/dev/null 2>&1
jj config set --repo user.email "rookery@example.invalid" >/dev/null 2>&1
git remote add origin "$work/origin"
jj git fetch >/dev/null 2>&1
jj bookmark track main@origin >/dev/null 2>&1

# A fresh repository has only the primary workspace; the badge and digest
# still call counts, so both shapes must work before any seat exists.
[ "$(rookery ls --counts --refresh)" = "0 0 0 0 0 0 0 0" ] || fail "fresh repo counts"
rookery ls --board --refresh | grep -Fq "rookery board -" || fail "fresh repo board"

jj workspace add "$ROOKERY_BASE/nixos-ws-alpha" --name alpha -r main@origin -m "alpha: started" >/dev/null 2>&1
jj workspace add "$ROOKERY_BASE/nixos-ws-beta" --name beta -r main@origin -m "beta: started" >/dev/null 2>&1
(
	cd "$ROOKERY_BASE/nixos-ws-alpha"
	echo alpha >a.txt
	jj describe -m "alpha: first" >/dev/null 2>&1
)

# The eight integers, in order: total empty merged unpushed inflight conflict
# stale waitold. The badge and the digest parse this line positionally.
counts=$(rookery ls --counts --refresh)
[ "$(printf '%s' "$counts" | wc -w)" -eq 8 ] || fail "counts is not 8 integers: $counts"
[ "$counts" = "2 1 0 1 0 0 1 0" ] || fail "unexpected counts: $counts"

# The board headings the popup and the digest render.
board=$(rookery ls --board --refresh)
printf '%s\n' "$board" | grep -Fq "rookery board - state derived from jj" || fail "board header missing"
printf '%s\n' "$board" | grep -Fq "IN PROGRESS (unpushed)" || fail "unpushed heading missing"
printf '%s\n' "$board" | grep -Fq "RECLAIMABLE (gc removes once idle and unoccupied)" || fail "reclaimable heading missing"
printf '%s\n' "$board" | grep -Fq "alpha: first" || fail "alpha missing from the board"

# Park and release: the marker lives beside the workspace and is read fresh.
rookery wait alpha "blocked on review" >/dev/null
[ -f "$ROOKERY_BASE/alpha.wait" ] || fail "wait marker not written"
rookery ls --board | grep -Fq "PARKED (waiting on the outside world)" || fail "parked heading missing"
rookery go alpha >/dev/null
[ -f "$ROOKERY_BASE/alpha.wait" ] && fail "wait marker survived go"

# gc keeps unpushed work.
rookery gc 2>&1 | grep -Fq "keeping 'alpha'" || fail "gc did not keep alpha"

# Clean marks: /workspace-done marks the calling workspace, and the daily
# unit sweeps the marks after gc. The sweep removes finished work and keeps
# unpushed work.
jj workspace add "$ROOKERY_BASE/nixos-ws-clean" --name clean -r main@origin -m "clean: started" >/dev/null 2>&1
(
	cd "$ROOKERY_BASE/nixos-ws-clean"
	rookery clean --current >/dev/null
)
[ -f "$ROOKERY_BASE/clean.clean" ] || fail "clean --current did not write the marker"
rookery clean alpha >/dev/null
sweep=$(rookery clean --apply)
printf '%s\n' "$sweep" | grep -Fq "keeping 'alpha' (unpushed)" || fail "clean --apply did not keep unpushed work: $sweep"
printf '%s\n' "$sweep" | grep -Fq "removed 'clean'" || fail "clean --apply did not remove the marked workspace: $sweep"
[ -d "$ROOKERY_BASE/nixos-ws-clean" ] && fail "clean --apply kept a finished marked workspace"
[ -f "$ROOKERY_BASE/clean.clean" ] && fail "the clean marker survived removal"
rookery clean --unmark alpha >/dev/null

# seat --json: the lead/worker protocol reads these fields by name. A fake
# herdr reports the calling session on one pane; the workspace lookup uses the
# fixture's registered alpha workspace.
unset REX_BLOCK OPENCODE_SESSION_ID
mkdir -p "$work/bin"
printf '#!%s\nprintf %s\n' "$(command -v bash)" "'{\"result\":{\"agents\":[{\"agent_session\":{\"value\":\"ses_contract\"},\"workspace_id\":\"w1\",\"tab_id\":\"t1\",\"pane_id\":\"p1\",\"agent_status\":\"idle\"}]}}\n'" >"$work/bin/herdr"
chmod +x "$work/bin/herdr"
seat=$(
	cd "$ROOKERY_BASE/nixos-ws-alpha"
	OPENCODE_SESSION_ID=ses_contract HERDR_BIN_PATH="$work/bin/herdr" rookery seat --json
)
printf '%s' "$seat" | jq -e '
  has("task") and has("dir") and has("herdr_workspace") and has("herdr_tab")
  and has("herdr_pane") and has("agent_session") and has("agent_status")
  and has("rex_session") and has("rex_window") and has("rex_block")
  and has("ready") and has("source")
' >/dev/null || fail "seat --json lost a contract field: $seat"
[ "$(printf '%s' "$seat" | jq -r .task)" = "alpha" ] || fail "seat task mismatch"
[ "$(printf '%s' "$seat" | jq -r .herdr_pane)" = "p1" ] || fail "seat pane mismatch"
[ "$(printf '%s' "$seat" | jq -r .agent_session)" = "ses_contract" ] || fail "seat session mismatch"
[ "$(printf '%s' "$seat" | jq -r .source)" = "herdr" ] || fail "seat source mismatch"
[ "$(printf '%s' "$seat" | jq -r .ready)" = "true" ] || fail "seat idle state is not ready"

# Rex seat: a live REX_BLOCK or the caller's rex-seat claim resolves the same
# block. No Rex server is needed; the fake answers block ls and block inspect,
# and the claim names a live pid.
cat >"$work/bin/rex" <<EOF
#!$(command -v bash)
set -euo pipefail
while [ "\${1:-}" = "--autostart=false" ] || [ "\${1:-}" = "--timeout" ]; do
  if [ "\${1:-}" = "--autostart=false" ]; then
    shift
  else
    shift 2
  fi
done
case "\${1:-}" in
  session)
    printf '{"sessions":[{"session_id":"session:contract"}]}\n'
    ;;
  window)
    printf '{"session_id":"session:contract","window_id":"window:contract","block_ids":["block:contract"]}\n'
    ;;
  block)
    case "\${2:-}" in
      ls)
        printf 'block:contract\n'
        ;;
      inspect)
        printf '{"session_id":"session:contract","block":{"block_id":"block:contract","window_id":"window:contract"}}\n'
        ;;
      *) exit 2 ;;
    esac
    ;;
  *) exit 2 ;;
esac
EOF
chmod +x "$work/bin/rex"
mkdir -p "$XDG_STATE_HOME/opencode/rex-seat"
printf 'block:contract\n' >"$XDG_STATE_HOME/opencode/rex-seat/ses_rex_contract.$$"

rex_seat=$(
	cd "$ROOKERY_BASE/nixos-ws-alpha"
	OPENCODE_SESSION_ID=ses_rex_contract REX_BIN="$work/bin/rex" rookery seat --json
)
printf '%s' "$rex_seat" | jq -e '
  .source == "rex" and .task == "alpha" and .rex_block == "block:contract"
  and .rex_session == "session:contract" and .rex_window == "window:contract"
  and .agent_session == "ses_rex_contract" and .ready == true
' >/dev/null || fail "Rex seat claim did not resolve: $rex_seat"
pane_seat=$(
	cd "$ROOKERY_BASE/nixos-ws-alpha"
	env -u OPENCODE_SESSION_ID REX_BLOCK=block:contract REX_BIN="$work/bin/rex" rookery seat --json
)
printf '%s' "$pane_seat" | jq -e '
  .source == "rex" and .task == "alpha" and .rex_block == "block:contract"
  and .rex_session == "session:contract" and .rex_window == "window:contract"
  and .agent_session == "ses_rex_contract" and .ready == true
' >/dev/null || fail "REX_BLOCK seat did not resolve: $pane_seat"

# The Rex launcher's JSON is the worker contract. It creates the workspace in
# core and hands the window command to Rex; the fake returns the ids.
rookery task add --id rex-contract "Rex contract" >/dev/null
rex=$(
	REX_BIN="$work/bin/rex" rookery rex --task rex-contract --json --wait=0
)
printf '%s' "$rex" | jq -e '
  .task == "rex-contract" and .task_id == "rex-contract"
  and .rex_block == "block:contract" and .rex_session == "session:contract"
  and .rex_window == "window:contract" and .ready == false
' >/dev/null || fail "rex --json shape: $rex"
[ -d "$(printf '%s' "$rex" | jq -r .dir)" ] || fail "rex reported a missing directory: $rex"

# The pre-rename command resolves to the same binary, and the pre-rename
# environment names are read when the new names are unset.
command -v ocws >/dev/null 2>&1 || fail "ocws alias not installed"
[ "$(ocws ls --counts)" = "$(rookery ls --counts)" ] || fail "ocws alias differs"
alias_base="$ROOKERY_BASE"
ROOKERY_BASE='' OCWS_BASE="$alias_base" ocws wait alpha "alias fallback" >/dev/null
[ -f "$alias_base/alpha.wait" ] || fail "OCWS_BASE fallback was not honored"
ROOKERY_BASE='' OCWS_BASE="$alias_base" ocws go alpha >/dev/null

# The task-first read model, the lead seat and the audit. These are the 0.8.3
# shapes the fleet's lead protocol and digest consume.
jj workspace add "$ROOKERY_BASE/nixos-ws-gate" --name gate -r main@origin -m "gate: started" >/dev/null 2>&1
jj workspace add "$ROOKERY_BASE/nixos-ws-lead" --name lead -r main@origin -m "lead: started" >/dev/null 2>&1
rookery task add --id contract "Contract" >/dev/null
rookery task assign contract gate >/dev/null
(
	cd "$ROOKERY_BASE/nixos-ws-lead"
	rookery task lead contract >/dev/null
)
printf '%s\n' "$(rookery task list --json)" | jq -e 'select(.id == "contract" and .orchestrator == "lead")' >/dev/null 2>&1 || fail "task lead lost its link"
if rookery task archive contract 2>/dev/null; then fail "archive accepted a lead seat"; fi

mkdir -p "$work/reports"
printf 'ok\n' >"$work/reports/contract.md"
rookery task fact contract --pr https://example.invalid/pr/1 --pr-state merged --report "$work/reports/contract.md" >/dev/null
rookery task "done" contract >/dev/null
tasks=$(rookery ls --tasks --json)
printf '%s' "$tasks" | jq -e '.version == 2' >/dev/null || fail "task-first version is not 2: $tasks"
printf '%s' "$tasks" | jq -e '[.lanes[].lane] == ["ready","orchestrating","needs_you","review","done","stray","paused"]' >/dev/null || fail "lane vocabulary changed: $tasks"
printf '%s' "$tasks" | jq -e '.exceptions | has("stray") and has("blocked") and has("silent") and has("stale")' >/dev/null || fail "exceptions missing: $tasks"
card=$(printf '%s' "$tasks" | jq -c '[.. | objects | select(.id == "contract")][0]')
[ "$(printf '%s' "$card" | jq -r '.cleanup_eligible')" = "true" ] || fail "done contract is not cleanup eligible: $card"
[ "$(printf '%s' "$card" | jq -r '.pr_state')" = "merged" ] || fail "pr_state missing: $card"

before=$(sha256sum "$ROOKERY_BASE/tasks.json")
audit=$(rookery audit --json)
after=$(sha256sum "$ROOKERY_BASE/tasks.json")
[ "$before" = "$after" ] || fail "audit wrote the task store"
printf '%s' "$audit" | jq -e '.counts | has("stray") and has("blocked") and has("silent") and has("stale")' >/dev/null || fail "audit counts missing: $audit"

rookery clean --apply >/dev/null
rookery task release contract >/dev/null
printf '%s\n' "$(rookery task list --json)" | jq -e 'select(.id == "contract" and (has("orchestrator") | not))' >/dev/null 2>&1 || fail "task release kept the link"
rookery task archive contract >/dev/null

printf 'rookery consumer contract: ok\n'
