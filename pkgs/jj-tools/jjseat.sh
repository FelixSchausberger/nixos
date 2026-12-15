#!/usr/bin/env bash
# One jj workspace per agent seat. Creates and claims a workspace at
# main@origin, titles it once OpenCode names the session, and reclaims it only
# after the work is empty or absorbed and no live process or recent session
# holds it. The base, age and session thresholds are runtime overrides so the
# cleanup matrix can exercise the live code without touching live seats.
set -euo pipefail

base="${JJSEAT_BASE:-${XDG_DATA_HOME:-$HOME/.local/share}/jjseat}"
gc_empty_age="${JJSEAT_GC_EMPTY_AGE:-21600}"
gc_age="${JJSEAT_GC_AGE:-86400}"
session_age="${JJSEAT_SESSION_AGE:-604800}"
wait_stale_days="${JJSEAT_WAIT_STALE_DAYS:-14}"
filler_re='^t-[0-9]{4,6}(-[0-9])?: started from main@origin$'
filler_title_re='^t-[0-9]{4,6}(-[0-9])?$'

die() {
	printf 'jjseat: %s\n' "$*" >&2; exit 1
}
info() { printf 'jjseat: %s\n' "$*"; }

# The TUI that runs a seat. JJSEAT_OPENCODE selects it, OPENCODE_BIN is the
# fallback name, and opencode is the default (the shared native client);
# opencode-native stays an alias for the same wrapper. Session creation stays
# on `opencode api` against the shared server, so a client with a private
# server cannot create the worker's session.
opencode_tui() { printf '%s' "${JJSEAT_OPENCODE:-${OPENCODE_BIN:-opencode}}"; }

valid_ws() { printf '%s' "$1" | grep -Eq '^[A-Za-z0-9][A-Za-z0-9._-]*$'; }

slugify() {
	printf '%s' "$1" |
		tr '[:upper:]' '[:lower:]' |
		tr -cs '[:alnum:]' '-' |
		sed -e 's/^-*//' -e 's/-*$//' |
		cut -c1-48 |
		sed -e 's/-*$//'
}

# The one-line form of a session title. A worker title appends this after the
# task, and the Rex window label is the slugified title cut at 48 characters, so
# the orchestrator part stays short enough for the task to remain readable. The
# orchestrator's own `o: ` role prefix is stripped by its caller first.
short_title() {
	local text
	text="$(printf '%s' "${1:-}" | tr '\n\t' '  ' | sed -e 's/  */ /g' -e 's/^ //' -e 's/ $//')"
	[ -n "$text" ] || return 0
	printf '%s' "${text:0:24}" | sed -e 's/ *$//'
}

root="$(jj workspace root 2>/dev/null)" || die "not inside a jj workspace"
root="$(realpath -m "$root")"
base="$(realpath -m "$base")"
mkdir -p "$base" 2>/dev/null || die "cannot create the jjseat base: $base"
[ -w "$base" ] || die "jjseat base is not writable: $base"

ws_names() { jj --ignore-working-copy workspace list -T 'name ++ "\n"' 2>/dev/null; }
ws_exists() {
	local names
	names="$(ws_names)"
	grep -qx "$1" <<<"$names"
}
# jj reports the stored root even when the directory is gone. A workspace
# whose root is unknown (none) is not evidence that it belongs under this
# base, so the cleanup paths skip it instead of fabricating a path that could
# match a legacy workspace.
ws_root_for() {
	local name wsroot=""
	while IFS=$'\t' read -r name wsroot; do
		if [ "$name" = "$1" ]; then break; fi
		wsroot=""
	done < <(jj --ignore-working-copy workspace list -T 'name ++ "\t" ++ root ++ "\n"' 2>/dev/null)
	case "$wsroot" in '' | none) return 0 ;; esac
	realpath -m "$wsroot"
}
dir_for() { printf '%s/ws-%s' "$base" "$1"; }
wait_marker_for() { printf '%s/%s.wait' "$base" "$1"; }
done_marker_for() { printf '%s/%s.done' "$base" "$1"; }
owner_marker_for() { printf '%s/%s.owner' "$base" "$1"; }
name_for_dir() {
	local here name wsroot
	here="$(realpath -m "$1")"
	while IFS=$'\t' read -r name wsroot; do
		[ -n "$name" ] || continue
		case "$here/" in
		"$(realpath -m "$wsroot")/"*)
			printf '%s' "$name"; return 0
			;;
		esac
	done < <(jj --ignore-working-copy workspace list -T 'name ++ "\t" ++ root ++ "\n"' 2>/dev/null)
	return 1
}
current_name() { name_for_dir "$PWD"; }

# One jj call classifies a workspace: C conflict, E empty, R remote bookmark,
# M contained in main@origin. Off-main commits with content are tested for
# absorption into main@origin, which is how a squash-merged PR counts as done.
absorbed() {
	local cid="$1" out
	local -a files=()
	out="$(jj --ignore-working-copy diff -r "$cid" --name-only 2>/dev/null)" || return 2
	[ -n "$out" ] || return 0
	mapfile -t files <<<"$out"
	out="$(jj --ignore-working-copy diff --from 'main@origin' --to "$cid" -- "${files[@]}" 2>/dev/null)" || return 2
	[ -z "$out" ]
}
state_of() {
	local ws="$1" desc lines cid flags conflict=0 offmain=0 work=0 remote=0
	desc="$(jj --ignore-working-copy log --no-graph -r "$ws@" -T 'description.first_line()' 2>/dev/null)" || return 1
	lines="$(jj --ignore-working-copy log --no-graph -r "$ws@ | (ancestors($ws@) ~ ::main@origin)" \
		-T 'commit_id ++ " " ++ if(self.conflict(), "C", "-") ++ if(self.empty(), "E", "-") ++ if(self.remote_bookmarks().any(|b| b.remote() == "origin"), "R", "-") ++ if(self.contained_in("::main@origin"), "M", "-") ++ "\n"' 2>/dev/null)" || return 1
	[ -n "$lines" ] || return 1
	while read -r cid flags; do
		[ -n "$cid" ] || continue
		case "$flags" in *C*) conflict=1 ;; esac
		case "$flags" in *M*) continue ;; esac
		case "$flags" in
		*E*) ;;
		*)
			offmain=1
			case "$flags" in *R*) remote=1 ;; esac
			if ! absorbed "$cid"; then work=1; fi
			;;
		esac
	done <<<"$lines"
	if [ "$conflict" = 1 ]; then
		printf 'conflict\t%s' "$desc"
	elif [ "$offmain" = 0 ]; then
		printf 'empty\t%s' "$desc"
	elif [ "$work" = 0 ]; then
		printf 'merged\t%s' "$desc"
	elif [ "$remote" = 1 ]; then
		printf 'in-flight\t%s' "$desc"
	else
		printf 'unpushed\t%s' "$desc"
	fi
}

# Process liveness: any process whose cwd is under the workspace, excluding
# MCP/LSP daemons that outlive their parent. One /proc scan per invocation.
live_exclude='(^|/)[^ ]*(mcp-[a-z0-9._-]+-wrapped|nix-language-server)[^ ]*'
declare -A proc_pids=()
proc_loaded=0
proc_load() {
	local path cwd pid dir
	proc_loaded=1
	while IFS=$'\t' read -r path cwd; do
		[ -n "$cwd" ] || continue
		pid="${path#/proc/}"
		pid="${pid%%/*}"
		dir="$cwd"
		while [ -n "$dir" ] && [ "$dir" != / ]; do
			proc_pids["$dir"]+="$pid "
			dir="${dir%/*}"
		done
	done < <(find /proc/[0-9]*/cwd -maxdepth 0 -printf '%p\t%l\n' 2>/dev/null || true)
}
ws_live() {
	local target="$1" pid cmd
	local -a argv=() pids=()
	[ "$proc_loaded" = 1 ] || proc_load
	read -r -a pids <<<"${proc_pids[$target]:-}" || true
	for pid in "${pids[@]}"; do
		argv=()
		mapfile -d '' -t argv 2>/dev/null <"/proc/$pid/cmdline" || argv=()
		cmd="${argv[*]}"
		[[ $cmd =~ $live_exclude ]] && continue
		return 0
	done
	return 1
}

# One read-only session-database query. A missing DB or schema is no session
# evidence, not a failure. The file: URI opens the database read-only so the
# cleanup path can never mutate a live session store.
session_db() {
	printf '%s' "${OPENCODE_DB:-${XDG_DATA_HOME:-$HOME/.local/share}/opencode/opencode.db}"
}
declare -A session_dirs=()
session_loaded=0
session_load() {
	local db since dir
	db="$(session_db)"
	session_loaded=1
	[ -r "$db" ] || return 0
	since=$((($(date +%s) - session_age) * 1000))
	while IFS= read -r dir; do
		[ -n "$dir" ] || continue
		session_dirs["$dir"]=1
	done < <(sqlite3 -cmd '.timeout 2000' "file:$db?mode=ro" \
		"select distinct directory from session_v2 where time_archived is null and time_updated >= $since" 2>/dev/null || true)
}
ws_session_recent() {
	[ "$session_loaded" = 1 ] || session_load
	[ -n "${session_dirs[$1]:-}" ]
}

# Session IDs recorded at a workspace, archived excluded. A missing database
# or schema is no evidence, not a failure.
ws_session_ids() {
	local db dir_sql
	db="$(session_db)"
	dir_sql="${1//\'/\'\'}"
	[ -r "$db" ] || return 0
	sqlite3 -cmd '.timeout 2000' "file:$db?mode=ro" \
		"select id from session_v2 where directory = '$dir_sql' and time_archived is null;" 2>/dev/null || true
}

# A live claim means an OpenCode TUI still shows the session; its tool shell
# can write to the workspace even when no process has the directory as cwd.
# Claims left by a dead TUI are removed here.
ws_session_live() {
	local dir="$1" id claim pid
	local state="${XDG_STATE_HOME:-$HOME/.local/state}/opencode/rex-seat"
	[ -d "$state" ] || return 1
	while IFS= read -r id; do
		[ -n "$id" ] || continue
		for claim in "$state/$id".*; do
			[ -f "$claim" ] || continue
			pid="${claim##*.}"
			# A recycled PID is not a TUI; both cases are stale claims.
			if [ ! -d "/proc/$pid" ] ||
				! tr '\0' ' ' <"/proc/$pid/cmdline" 2>/dev/null | grep -q 'opencode'; then
				rm -f -- "$claim" 2>/dev/null || true
				continue
			fi
			return 0
		done
	done < <(ws_session_ids "$dir")
	return 1
}

# True when any entry under the workspace changed at or after the epoch.
ws_touched_since() { [ -n "$(find "$1" -newermt "@$2" -print -quit 2>/dev/null)" ]; }

# The owner marker records the worker session that claimed an orchestrated
# seat. It is the one-writer guard and the report handoff; a background tab is
# not a claim, so the session record, not the TUI, decides liveness.
owner_session() {
	local id
	id="$(sed -n 's/^session=//p' "$(owner_marker_for "$1")" 2>/dev/null | head -1)"
	case "$id" in
	ses_*) ;;
	*) die "owner marker for '$1' has no valid session" ;;
	esac
	case "$id" in
	*[!A-Za-z0-9_]*) die "owner marker for '$1' has an invalid session" ;;
	esac
	printf '%s\n' "$id"
}

# 0 live (unarchived), 1 archived, anything else unknown. A missing database
# or row is unknown: callers fail closed rather than assume a seat is free.
session_archived() {
	local id="$1" db out
	case "$id" in
	ses_*) ;;
	*) return 2 ;;
	esac
	case "$id" in
	*[!A-Za-z0-9_]*) return 2 ;;
	esac
	db="$(session_db)"
	[ -r "$db" ] || return 2
	out="$(sqlite3 -cmd '.timeout 2000' "file:$db?mode=ro" \
		"select case when time_archived is null then 0 else 1 end from session_v2 where id = '$id' limit 1;" 2>/dev/null)" || return 2
	case "$out" in 0 | 1) printf '%s\n' "$out" ;; *) return 2 ;; esac
}

# gc owner hold: the owner marker keeps its seat while the recorded session is
# unarchived. A malformed marker or an unreadable session state is a hold too;
# only a confirmed archived session releases the seat. The 7-day
# ws_session_recent window is not a substitute: an unarchived owner can be
# older than that and still be the one writer.
owner_hold() {
	local ws="$1" sid
	[ -f "$(owner_marker_for "$ws")" ] || return 1
	sid="$(sed -n 's/^session=//p' "$(owner_marker_for "$ws")" 2>/dev/null | head -1)"
	case "$sid" in
	ses_*) ;;
	*) return 0 ;;
	esac
	case "$sid" in
	*[!A-Za-z0-9_]*) return 0 ;;
	esac
	case "$(session_archived "$sid" 2>/dev/null)" in
	1) return 1 ;;
	*) return 0 ;;
	esac
}

session_field() {
	local id="$1" field="$2" db
	case "$id" in
	ses_*) ;;
	*) return 0 ;;
	esac
	case "$id" in
	*[!A-Za-z0-9_]*) return 0 ;;
	esac
	case "$field" in agent | idle_outcome | time_archived | time_updated) ;; *) return 1 ;; esac
	db="$(session_db)"
	[ -r "$db" ] || return 0
	sqlite3 -cmd '.timeout 2000' "file:$db?mode=ro" \
		"select coalesce($field, '') from session_v2 where id = '$id' limit 1;" 2>/dev/null || true
}

# Live owner markers count when their session is unarchived or unknown. The
# optional argument narrows the count to the workers one orchestrator spawned; a
# manual seat records no orchestrator and counts only against the global cap, so
# both caps share this one pass and cannot drift apart.
owner_count() {
	local want="${1:-}" db marker id orch live=0
	db="$(session_db)"
	[ -r "$db" ] || die "session database is not readable: $db"
	for marker in "$base"/*.owner; do
		[ -f "$marker" ] || continue
		if [ -n "$want" ]; then
			orch="$(sed -n 's/^orchestrator=//p' "$marker" | head -1)"
			[ "$orch" = "$want" ] || continue
		fi
		id="$(sed -n 's/^session=//p' "$marker" | head -1)"
		case "$(session_archived "$id" 2>/dev/null)" in
		1) ;;
		*) live=$((live + 1)) ;;
		esac
	done
	printf '%s\n' "$live"
}

owner_live_count() { owner_count ""; }
owner_orch_count() { owner_count "${1:-${OPENCODE_SESSION_ID:-}}"; }

# The title of the orchestrator session that is spawning, for the worker title
# prefix. A manual caller, an archived session or a failed lookup yields
# nothing: the prefix is cosmetic and never blocks a spawn. The orchestrator
# session title carries its own `o: ` role prefix, which is not repeated in the
# worker title.
orchestrator_label() {
	local orch="$1" title
	case "$orch" in
	ses_*) ;;
	*) return 0 ;;
	esac
	case "$orch" in
	*[!A-Za-z0-9_]*) return 0 ;;
	esac
	title="$(opencode api get "/api/session/$orch" 2>/dev/null | jq -r '.data.title // empty' 2>/dev/null)" || return 0
	title="${title#o: }"
	short_title "$title"
}

write_owner() {
	local ws="$1" sid="$2" orch="$3" task="$4" brief="$5" report="$6" dir="$7"
	(
		umask 077
		printf 'session=%s\norchestrator=%s\ntask=%s\nworkspace=%s\nbrief=%s\nreport=%s\ndir=%s\ncreated=%s\n' \
			"$sid" "$orch" "$task" "$ws" "$brief" "$report" "$dir" "$(date +%s)" >"$(owner_marker_for "$ws")"
	)
}

# One API call for both orchestrated workers and manual seats. The shared
# server owns the session; a missing server is a hard failure. The caller
# writes the owner marker or opens the TUI at the returned id.
session_create() {
	local dir="$1" agent="$2" title="$3" metadata="${4:-null}" payload out id
	command -v opencode >/dev/null 2>&1 || die "opencode is not on PATH"
	[ -d "$dir" ] || die "session directory is missing: $dir"
	payload="$(jq -n --arg dir "$dir" --arg agent "$agent" --arg title "$title" --argjson metadata "$metadata" \
		'{location: {directory: $dir}, agent: $agent, title: $title} + (if $metadata == null then {} else {metadata: $metadata} end)')" ||
		die "cannot build the session request"
	out="$(opencode api post /api/session -d "$payload" 2>/dev/null)" ||
		die "cannot create the session; is the OpenCode server running?"
	id="$(printf '%s' "$out" | jq -r '.data.id // empty' 2>/dev/null)" ||
		die "cannot read the session response"
	case "$id" in
	ses_*) ;;
	*) die "opencode did not return a session id" ;;
	esac
	printf '%s\n' "$id"
}

gh_repo() {
	local url
	url="$(jj git remote list 2>/dev/null | sed -n 's/^origin[[:space:]]\{1,\}//p')"
	[ -n "$url" ] || return 1
	printf '%s' "$url" | sed -E 's#\.git$##; s#^.*[:/]([^/]+/[^/]+)$#\1#'
}

# Remote bookmark names carried by off-main commits of a workspace.
remote_names() {
	local ws="$1"
	jj --ignore-working-copy log --no-graph -r "$ws@ | (ancestors($ws@) ~ ::main@origin)" \
		-T 'remote_bookmarks.map(|b| if(b.remote() == "origin", b.name(), "")).join("\n") ++ "\n"' 2>/dev/null | sed '/^$/d' | sort -u
}

# A branch without a PR is a distinct result (exit 2), not an unknown state:
# `gh pr view` fails for a branch with no PR, so the list form is required.
pr_state() {
	local name="$1" repo out
	repo="$(gh_repo)" || return 1
	command -v gh >/dev/null 2>&1 || return 1
	out="$(GH_REPO="$repo" gh pr list --head "$name" --state all --limit 1 --json state,url \
		--jq '.[0] | select(. != null) | [.state, .url] | @tsv' 2>/dev/null)" || return 1
	[ -n "$out" ] || return 2
	printf '%s' "$out"
}
pr_guard() {
	local ws="$1" name out rc state url
	while IFS= read -r name; do
		[ -n "$name" ] || continue
		if out="$(pr_state "$name")"; then
			rc=0
		else
			rc=$?
		fi
		if [ "$rc" -ne 0 ]; then
			if [ "$rc" -eq 2 ]; then
				printf 'no-pr\t%s\t\n' "$name"
			else
				printf 'unknown\t%s\t\n' "$name"
			fi
			continue
		fi
		state="${out%%$'\t'*}"
		url="${out#*$'\t'}"
		printf '%s\t%s\t%s\n' "$state" "$name" "$url"
	done < <(remote_names "$ws")
}

# allow_no_pr=1 treats a remote bookmark without a PR as safe because the
# absorption check is the proof; allow_no_pr=0 refuses it because an in-flight
# branch without a PR is not finished. Every record is newline-terminated: an
# unterminated unknown record is skipped by `while read`, which once turned a
# gh failure into a safe verdict.
pr_safe() {
	local ws="$1" allow_no_pr="$2" state name url
	while IFS=$'\t' read -r state name url; do
		[ -n "$state" ] || continue
		case "$state" in
		OPEN)
			printf 'open PR %s %s' "$name" "${url:-}"
			return 1
			;;
		MERGED | CLOSED) continue ;;
		no-pr)
			[ "$allow_no_pr" = 1 ] && continue
			printf 'no PR for %s' "$name"
			return 1
			;;
		*)
			printf 'cannot determine PR state for %s' "$name"
			return 1
			;;
		esac
	done < <(pr_guard "$ws")
	return 0
}

cmd_spawn() {
	local task="" brief="" report="" agent=worker orchestrator="${OPENCODE_SESSION_ID:-}" slug ws dir sid metadata max per_orch label title
	while [ "$#" -gt 0 ]; do
		case "$1" in
		--brief)
			shift
			[ "$#" -gt 0 ] || die "--brief needs a path"
			brief="$1"
			shift
			;;
		--report)
			shift
			[ "$#" -gt 0 ] || die "--report needs a path"
			report="$1"
			shift
			;;
		--agent)
			shift
			[ "$#" -gt 0 ] || die "--agent needs a name"
			agent="$1"
			shift
			;;
		--)
			shift
			break
			;;
		-*) die "unknown flag $1" ;;
		*)
			[ -z "$task" ] || die "spawn takes one task"
			task="$1"
			shift
			;;
		esac
	done
	[ -n "$task" ] || die "spawn needs a task"
	[ -n "$brief" ] || die "spawn needs --brief <path>"
	[ -r "$brief" ] || die "brief is not readable: $brief"
	slug="$(slugify "$task")"
	[ -n "$slug" ] || die "the task does not produce a workspace name"
	valid_ws "$slug" || die "invalid workspace name '$slug'"
	[ "$slug" = default ] && die "the name 'default' is reserved"
	ws="$slug"
	if ws_exists "$ws" || [ -e "$(dir_for "$ws")" ]; then
		die "a workspace named '$ws' already exists; choose another task"
	fi
	max="${JJSEAT_MAX_WORKERS:-4}"
	case "$max" in '' | *[!0-9]*) die "JJSEAT_MAX_WORKERS must be a number" ;; esac
	per_orch="${JJSEAT_MAX_PER_ORCHESTRATOR:-2}"
	case "$per_orch" in '' | *[!0-9]*) die "JJSEAT_MAX_PER_ORCHESTRATOR must be a number" ;; esac
	command -v opencode >/dev/null 2>&1 || die "opencode is not on PATH"
	opencode api get /api/info >/dev/null 2>&1 || die "the OpenCode server is unreachable"
	[ "$(owner_live_count)" -lt "$max" ] || die "already the maximum of $max live workers; land or archive one"
	if [ -n "$orchestrator" ]; then
		[ "$(owner_orch_count "$orchestrator")" -lt "$per_orch" ] ||
			die "already the maximum of $per_orch live workers from this orchestrator; land or archive one"
	fi
	# The worker title names its role and owner: the `w: ` prefix, the task,
	# then the orchestrator title. The task alone stays the workspace slug, the
	# change description, the metadata value and the marker task, so the seat
	# and the jj history keep the task-only name.
	label="$(orchestrator_label "$orchestrator")"
	title="w: $task"
	[ -z "$label" ] || title="$title · $label"
	dir="$(dir_for "$ws")"
	report="${report:-$base/$ws.report}"
	jj workspace add "$dir" --name "$ws" -r main@origin -m "$task: started from main@origin" --no-colocate >/dev/null
	metadata="$(jq -n --arg task "$task" --arg ws "$ws" --arg orch "$orchestrator" \
		'{jjseat: {task: $task, workspace: $ws, orchestrator: $orch}}')"
	if ! sid="$(session_create "$dir" "$agent" "$title" "$metadata")"; then
		info "workspace created at $dir but no session was started"
		info "inspect the OpenCode server, or remove it with 'jjseat rm --force $ws'"
		exit 1
	fi
	write_owner "$ws" "$sid" "$orchestrator" "$task" "$brief" "$report" "$dir"
	if ! opencode api post "/api/session/$sid/prompt" \
		-d "$(jq -n --arg text "Read and execute the brief at $brief. Work only in this seat; stop before push and wait for the orchestrator to relay the human's decision." '{text: $text, delivery: "queue"}')" >/dev/null 2>&1; then
		info "the session exists but the brief prompt could not be queued"
		info "retry with: jjseat tell $ws 'read $brief'"
	fi
	info "spawned '$ws' in $dir"
	info "session: $sid"
	info "report: $report"
}

cmd_workers() {
	local json=0 short=0 orchid="" marker ws dir sid agent state outcome pr report task orch archived idle prline prstate prurl
	local -a records=() lines=()
	while [ "$#" -gt 0 ]; do
		case "$1" in
		--json)
			json=1
			shift
			;;
		--short)
			short=1
			shift
			;;
		--orchestrator)
			shift
			[ "$#" -gt 0 ] || die "--orchestrator needs a session id"
			orchid="$1"
			shift
			;;
		-*) die "unknown flag $1" ;;
		*) die "unexpected argument $1" ;;
		esac
	done
	if [ -n "$orchid" ]; then
		case "$orchid" in
		ses_*) ;;
		*) die "invalid orchestrator session id '$orchid'" ;;
		esac
		case "$orchid" in
		*[!A-Za-z0-9_]*) die "invalid orchestrator session id '$orchid'" ;;
		esac
	fi
	[ "$json" = 0 ] || [ "$short" = 0 ] || die "--json and --short are exclusive"
	if [ "$json" = 0 ] && [ "$short" = 0 ]; then
		printf '%-28s %-28s %-8s %-10s %-10s %-6s %s\n' WORKSPACE SESSION AGENT STATE OUTCOME PR REPORT
	fi
	for marker in "$base"/*.owner; do
		[ -f "$marker" ] || continue
		ws="$(basename "$marker" .owner)"
		sid="$(sed -n 's/^session=//p' "$marker" | head -1)"
		task="$(sed -n 's/^task=//p' "$marker" | head -1)"
		orch="$(sed -n 's/^orchestrator=//p' "$marker" | head -1)"
		# The filter narrows the listing to one orchestrator's workers before
		# any jj or gh lookup runs; a manual seat (no orchestrator) never
		# matches.
		if [ -n "$orchid" ] && [ "$orch" != "$orchid" ]; then continue; fi
		report="$(sed -n 's/^report=//p' "$marker" | head -1)"
		dir="$(ws_root_for "$ws")"
		state="stale"
		if [ -n "$dir" ] && [ -d "$dir" ]; then
			state="$(state_of "$ws" 2>/dev/null || printf unknown)"
			state="${state%%$'\t'*}"
		fi
		agent="$(session_field "$sid" agent 2>/dev/null || true)"
		agent="${agent:--}"
		idle="$(session_field "$sid" idle_outcome 2>/dev/null || true)"
		archived="$(session_field "$sid" time_archived 2>/dev/null || true)"
		if [ -n "$archived" ]; then
			outcome=archived
		elif [ -n "$idle" ]; then
			outcome="$idle"
		else
			outcome=active
		fi
		pr="-"
		prstate=""
		prurl=""
		prline="$(pr_guard "$ws" 2>/dev/null | head -1 || true)"
		if [ -n "$prline" ]; then
			IFS=$'\t' read -r prstate _ prurl <<<"$prline"
			pr="${prurl:-$prstate}"
		fi
		if [ "$json" = 1 ]; then
			records+=("$(jq -n --arg ws "$ws" --arg session "$sid" --arg agent "$agent" --arg state "$state" --arg outcome "$outcome" --arg pr "$pr" --arg report "$report" --arg task "$task" --arg orchestrator "$orch" \
				'{workspace: $ws, session: $session, agent: $agent, state: $state, outcome: $outcome, pr: (if $pr == "-" then null else $pr end), report: $report, task: $task, orchestrator: $orchestrator}')")
		elif [ "$short" = 1 ]; then
			lines+=("$ws $state $outcome")
		else
			printf '%-28s %-28s %-8s %-10s %-10s %-6s %s\n' "$ws" "$sid" "$agent" "$state" "$outcome" "$pr" "$report"
		fi
	done
	# --short is for a caller reading the listing through a terminal: one record
	# per line, fields separated by a space (a workspace name and a jj state have
	# none), and a leading count so a wrapped or truncated line is detectable
	# instead of silently dropping a worker.
	if [ "$short" = 1 ]; then
		printf '#workers %d\n' "${#lines[@]}"
		if [ "${#lines[@]}" -gt 0 ]; then
			printf '%s\n' "${lines[@]}"
		fi
	fi
	if [ "$json" = 1 ]; then
		if [ "${#records[@]}" -eq 0 ]; then
			printf '[]\n'
		else
			printf '%s\n' "${records[@]}" | jq -s '.'
		fi
	fi
}

cmd_tell() {
	local ws="${1:-}" text sid
	[ -n "$ws" ] || die "tell needs a workspace"
	shift || true
	text="$*"
	[ -n "$text" ] || die "tell needs a message"
	[ -f "$(owner_marker_for "$ws")" ] || die "no owner marker for '$ws'"
	sid="$(owner_session "$ws")"
	case "$(session_archived "$sid" 2>/dev/null)" in
	0) ;;
	*) die "the owner session for '$ws' is not live" ;;
	esac
	opencode api post "/api/session/$sid/prompt" \
		-d "$(jq -n --arg text "$text" '{text: $text, delivery: "queue"}')" >/dev/null ||
		die "cannot queue the message for '$ws'"
	info "queued a message for '$ws'"
}

# The orchestrator an owner marker names, required live. A prompt sent to an
# archived session would vanish, so the caller fails closed instead of
# reporting a wake that cannot arrive.
owner_orchestrator() {
	local ws="$1" orch
	orch="$(sed -n 's/^orchestrator=//p' "$(owner_marker_for "$ws")" 2>/dev/null | head -1)"
	[ -n "$orch" ] || die "owner marker for '$ws' has no orchestrator"
	case "$orch" in
	ses_*) ;;
	*) die "owner marker for '$ws' has an invalid orchestrator session" ;;
	esac
	case "$orch" in
	*[!A-Za-z0-9_]*) die "owner marker for '$ws' has an invalid orchestrator session" ;;
	esac
	case "$(session_archived "$orch" 2>/dev/null)" in
	0) ;;
	1) die "the orchestrator session for '$ws' is archived" ;;
	*) die "cannot determine the orchestrator session state for '$ws'; refusing" ;;
	esac
	printf '%s\n' "$orch"
}

# Queue the human's decision on the orchestrator named in the owner marker.
# The Rex review actions call this; they never use `tell`, which targets the
# worker, so a missing or archived orchestrator cannot be mistaken for a
# delivered decision.
cmd_tell_orchestrator() {
	local dry=0 ws="" orch text
	while [ "$#" -gt 0 ]; do
		case "$1" in
		--dry-run)
			dry=1
			shift
			;;
		-*) die "unknown flag $1" ;;
		*)
			[ -z "$ws" ] || break
			ws="$1"
			shift
			;;
		esac
	done
	[ -n "$ws" ] || die "tell-orchestrator needs a workspace"
	valid_ws "$ws" || die "invalid workspace name '$ws'"
	text="$*"
	[ -n "$text" ] || die "tell-orchestrator needs a message"
	[ -f "$(owner_marker_for "$ws")" ] || die "no owner marker for '$ws'"
	orch="$(owner_orchestrator "$ws")"
	if [ "$dry" = 1 ]; then
		printf 'tell-orchestrator: %s <- %s\n' "$orch" "$text"
		return 0
	fi
	opencode api post "/api/session/$orch/prompt" \
		-d "$(jq -n --arg text "$text" '{text: $text, delivery: "queue"}')" >/dev/null ||
		die "cannot queue the decision with the orchestrator for '$ws'"
	info "queued the decision for '$ws' with the orchestrator"
}

# Wake the orchestrator with the worker's report path. The worker calls this
# after writing its report, so the orchestrator can verify the merge; it never
# removes the owner marker or runs done, which the orchestrator owns.
cmd_report() {
	local dry=0 ws="" orch path text
	while [ "$#" -gt 0 ]; do
		case "$1" in
		--dry-run)
			dry=1
			shift
			;;
		-*) die "unknown flag $1" ;;
		*)
			[ -z "$ws" ] || break
			ws="$1"
			shift
			;;
		esac
	done
	[ -n "$ws" ] || die "report needs a workspace"
	valid_ws "$ws" || die "invalid workspace name '$ws'"
	[ -f "$(owner_marker_for "$ws")" ] || die "no owner marker for '$ws'"
	path="$(sed -n 's/^report=//p' "$(owner_marker_for "$ws")" | head -1)"
	[ -n "$path" ] || die "owner marker for '$ws' has no report path"
	[ -s "$path" ] || die "the report for '$ws' is missing or empty: $path"
	orch="$(owner_orchestrator "$ws")"
	text="worker $ws finished; report at $path"
	[ "$#" -eq 0 ] || text="$text: $*"
	if [ "$dry" = 1 ]; then
		printf 'report: %s <- %s\n' "$orch" "$text"
		return 0
	fi
	opencode api post "/api/session/$orch/prompt" \
		-d "$(jq -n --arg text "$text" '{text: $text, delivery: "queue"}')" >/dev/null ||
		die "cannot queue the report with the orchestrator for '$ws'"
	info "queued the completion report for '$ws'"
}

cmd_block() {
	local id="${OPENCODE_SESSION_ID:-}" state file pid found=""
	[ -n "$id" ] || die "OPENCODE_SESSION_ID is not set"
	case "$id" in
	ses_*) ;;
	*) die "invalid OPENCODE_SESSION_ID '$id'" ;;
	esac
	case "$id" in
	*[!A-Za-z0-9_]*) die "invalid OPENCODE_SESSION_ID '$id'" ;;
	esac
	state="${XDG_STATE_HOME:-$HOME/.local/state}/opencode/rex-seat"
	[ -d "$state" ] || die "no Rex claim directory: $state"
	for file in "$state/$id".*; do
		[ -f "$file" ] || continue
		pid="${file##*.}"
		[ -d "/proc/$pid" ] || continue
		tr '\0' ' ' <"/proc/$pid/cmdline" 2>/dev/null | grep -q 'opencode' || continue
		[ -n "$found" ] && die "more than one live Rex claim for '$id'"
		found="$(cat "$file")"
	done
	[ -n "$found" ] || die "no live Rex claim for '$id'; open the conversation in the TUI first"
	printf '%s\n' "$found"
}

cmd_new() {
	local title="" ws dir desc slug named=0 no_exec=0 n=2 sid
	local -a extra=()
	while [ "$#" -gt 0 ]; do
		case "$1" in
		--)
			shift
			extra=("$@")
			break
			;;
		--no-exec)
			no_exec=1
			shift
			;;
		-*) die "unknown flag $1" ;;
		*)
			title="$1"
			shift
			;;
		esac
	done
	if [ "$no_exec" = 1 ] && [ "${#extra[@]}" -gt 0 ]; then
		die "--no-exec cannot pass arguments to a TUI"
	fi
	if [ -n "$title" ]; then
		named=1
		# An explicit filler title is what ctrl+alt+n sends on a second press
		# in the same second. Treat it as a filler so the loop below suffixes
		# it instead of reopening the workspace the first press created.
		if [[ "$title" =~ $filler_title_re ]]; then named=0; fi
	else
		title="t-$(date +%H%M%S)"
	fi
	slug="$(slugify "$title")"
	if [ -z "$slug" ]; then
		slug="t-$(date +%H%M%S)"
		title="$slug"
		named=0
	fi
	[ "$slug" = default ] && die "the name 'default' is reserved"
	if [ "$named" = 1 ] && ws_exists "$slug"; then
		if [ "$no_exec" = 1 ]; then
			cmd_open "$slug" --no-exec
		else
			cmd_open "$slug" -- "${extra[@]}"
		fi
		return
	fi
	ws="$slug"
	while ws_exists "$ws" || [ -e "$(dir_for "$ws")" ]; do
		ws="$slug-$n"
		n=$((n + 1))
		[ "$n" -gt 9 ] && die "too many workspaces named $slug"
	done
	valid_ws "$ws" || die "invalid workspace name '$ws'"
	dir="$(dir_for "$ws")"
	desc="$title: started from main@origin"
	jj workspace add "$dir" --name "$ws" -r main@origin -m "$desc" --no-colocate >/dev/null
	if [ -f "$dir/.envrc" ] && jj --ignore-working-copy file show -r main@origin .envrc 2>/dev/null | cmp -s - "$dir/.envrc"; then
		(cd "$dir" && direnv allow . >/dev/null 2>&1) || true
	fi
	if [ "$no_exec" = 1 ]; then
		printf '%s\n' "$dir"
		return
	fi
	if ! sid="$(session_create "$dir" worker "$title")"; then
		info "workspace created at $dir but no session was started"
		info "inspect the OpenCode server, then start it again from the workspace"
		exit 1
	fi
	cd "$dir"
	exec "$(opencode_tui)" --session "$sid" "${extra[@]}"
}

cmd_open() {
	local ws="" dir no_exec=0 force=0 owner rc
	local -a extra=()
	while [ "$#" -gt 0 ]; do
		case "$1" in
		--)
			shift
			extra=("$@")
			break
			;;
		--no-exec)
			no_exec=1
			shift
			;;
		--force)
			force=1
			shift
			;;
		-*) die "unknown flag $1" ;;
		*)
			ws="$1"
			shift
			;;
		esac
	done
	if [ "$no_exec" = 1 ] && [ "${#extra[@]}" -gt 0 ]; then
		die "--no-exec cannot pass arguments to a TUI"
	fi
	[ -n "$ws" ] || die "workspace name is required"
	[ "$ws" = default ] && die "the primary checkout is not a seat"
	ws_exists "$ws" || die "no workspace named '$ws'"
	dir="$(ws_root_for "$ws")"
	[ -n "$dir" ] || die "cannot resolve the directory of '$ws'; refusing"
	[ -d "$dir" ] || die "workspace directory is missing: $dir"
	if [ -f "$(owner_marker_for "$ws")" ]; then
		owner="$(owner_session "$ws")"
		case "$(session_archived "$owner" 2>/dev/null)" in
		0) die "'$ws' has a live owner session; archive it before opening" ;;
		1) rip "$(owner_marker_for "$ws")" ;;
		*) die "cannot determine the owner session state for '$ws'; refusing" ;;
		esac
	fi
	if [ "$force" = 0 ]; then
		ws_live "$dir" && die "'$ws' already has a live process; close it first, or --force"
		ws_session_live "$dir" && die "'$ws' has a live OpenCode session; close its tab first, or --force"
	fi
	if [ "$no_exec" = 1 ]; then
		printf '%s\n' "$dir"
		return
	fi
	# Success means the TUI exited 0. A non-zero exit (failed start, crash,
	# interrupt) keeps .done so gc still sees the seat as done; while the TUI
	# runs, the live process and the session claim, not this marker, hold it.
	client="$(opencode_tui)"
	command -v "$client" >/dev/null 2>&1 || die "$client is not on PATH; refusing to start"
	cd "$dir" || die "cannot enter '$dir'; refusing to start"
	"$client" "${extra[@]}" || {
		rc=$?
		exit "$rc"
	}
	if [ -f "$(done_marker_for "$ws")" ]; then
		rip "$(done_marker_for "$ws")"
	fi
	exit 0
}

rex_rename() {
	local label="$1"
	[ -n "${REX_BLOCK:-}" ] || return 0
	command -v rex >/dev/null 2>&1 || return 0
	rex window rename "$label" >/dev/null 2>&1 || true
}

# --dir resolves the workspace from a session's location instead of the TUI's
# cwd; --no-window keeps a shared Rex window from following whichever
# conversation renamed last.
cmd_title() {
	local dir="" no_window=0 text name ws desc slug final n=2
	while [ "$#" -gt 0 ]; do
		case "$1" in
		--dir)
			shift
			if [ "$#" -eq 0 ]; then die "--dir needs a path"; fi
			dir="$1"
			shift
			;;
		--no-window)
			no_window=1
			shift
			;;
		--)
			shift
			break
			;;
		-*) die "unknown flag $1" ;;
		*) break ;;
		esac
	done
	text="$*"
	[ -n "$text" ] || die "title text is required"
	if [ -n "$dir" ]; then
		name="$(name_for_dir "$dir")" || die "not inside a registered workspace: $dir"
	else
		name="$(current_name)" || die "not inside a registered workspace"
	fi
	[ "$name" = default ] && {
		info "the primary checkout is not a seat; nothing to title"
		return 0
	}
	ws="$(ws_root_for "$name")"
	[ -n "$ws" ] || die "cannot resolve the directory of '$name'; refusing"
	case "$ws/" in
	"$base/"*) ;;
	*) die "'$name' lives outside the jjseat base; refusing to title it" ;;
	esac
	# The caller may be a TUI in another workspace; read and rewrite the target
	# workspace's @, not the caller's.
	cd "$ws"
	desc="$(jj --ignore-working-copy log --no-graph -r @ -T 'description.first_line()' 2>/dev/null)"
	slug="$(slugify "$text")"
	if ! printf '%s' "$desc" | grep -Eq "$filler_re"; then
		if [ -n "$slug" ] && [ "$no_window" = 0 ]; then rex_rename "$slug"; fi
		return 0
	fi
	[ -n "$slug" ] || return 0
	final="$slug"
	while [ "$final" != "$name" ] && ws_exists "$final"; do
		[ "$n" -gt 9 ] && die "too many workspaces named $slug"
		final="$slug-$n"
		n=$((n + 1))
	done
	if [ "$final" != "$name" ]; then
		jj workspace rename "$final"
	fi
	jj describe -m "$text"
	if [ "$no_window" = 0 ]; then rex_rename "$final"; fi
	info "claimed '$name' as '$final'"
}

# The location of a live session, for callers that know the session but not
# the workspace its TUI launched in.
cmd_session_dir() {
	local id="${1:-}" db dir
	[ -n "$id" ] || die "session id is required"
	case "$id" in
	ses_*) ;;
	*) die "invalid session id '$id'" ;;
	esac
	case "$id" in
	*[!A-Za-z0-9_]*) die "invalid session id '$id'" ;;
	esac
	db="$(session_db)"
	[ -r "$db" ] || die "session database is not readable: $db"
	dir="$(sqlite3 -cmd '.timeout 2000' "file:$db?mode=ro" \
		"select directory from session_v2 where id = '$id' and time_archived is null limit 1;" 2>/dev/null)" || die "cannot read the session database"
	[ -n "$dir" ] || die "no live session location for '$id'"
	[ -d "$dir" ] || die "session location is gone: $dir"
	printf '%s\n' "$dir"
}

# The primary checkout is the `default` workspace. The TUI shortcut resolves it
# from any seat to create the orchestrator session there.
cmd_primary() {
	local dir
	dir="$(ws_root_for default)"
	[ -n "$dir" ] || die "cannot resolve the primary checkout"
	printf '%s\n' "$dir"
}

cmd_ls() {
	local name dir state desc live session marker
	printf '%-32s %-10s %-8s %-8s %s\n' WORKSPACE STATE LIVE SESSION TITLE
	while IFS= read -r name; do
		[ "$name" = default ] && continue
		dir="$(ws_root_for "$name")"
		state="$(state_of "$name" 2>/dev/null || printf 'unknown')"
		desc="${state#*$'\t'}"
		state="${state%%$'\t'*}"
		live=-
		if [ -n "$dir" ] && ws_live "$dir"; then live=yes; fi
		session=-
		if [ -n "$dir" ] && ws_session_recent "$dir"; then session=yes; fi
		marker=-
		if [ -f "$(wait_marker_for "$name")" ]; then marker="wait"; fi
		if [ -f "$(done_marker_for "$name")" ]; then marker="done"; fi
		printf '%-32s %-10s %-8s %-8s %s %s\n' "$name" "$state" "$live" "$session" "$marker" "$desc"
	done < <(ws_names)
}

bookmark_done() {
	local name="$1"
	jj bookmark set "done/$name" -r "$name@" >/dev/null 2>&1 || die "cannot create the done bookmark for '$name'; refusing"
}

print_commits() {
	local name="$1"
	jj --ignore-working-copy log --no-graph -r "$name@ | (ancestors($name@) ~ ::main@origin)" \
		-T 'commit_id.short() ++ " " ++ description.first_line() ++ "\n"' >&2 || true
}

cmd_done() {
	local mark=0 force=0 name="" dir state desc out pr orch current
	while [ "$#" -gt 0 ]; do
		case "$1" in
		--mark)
			mark=1
			shift
			;;
		--force)
			force=1
			shift
			;;
		-*) die "unknown flag $1" ;;
		*)
			name="$1"
			shift
			;;
		esac
	done
	if [ -z "$name" ]; then
		name="$(current_name)" || die "not inside a registered workspace"
	fi
	[ "$name" = default ] && die "the primary checkout cannot be removed"
	ws_exists "$name" || die "no workspace named '$name'"
	dir="$(ws_root_for "$name")"
	[ -n "$dir" ] || die "cannot resolve the directory of '$name'; refusing"
	case "$dir/" in
	"$base/"*) ;;
	*) die "'$name' lives outside $base; refusing to remove it" ;;
	esac
	[ -d "$dir" ] || die "workspace directory is missing: $dir; run 'jjseat gc' to forget it"
	[ "$dir" = "$root" ] && [ "$mark" = 0 ] && die "'$name' is the current workspace; use --mark and close the tab"

	# --mark is the orchestrator's release path and the in-TUI /done path. A
	# worker may mark its own current seat; marking another seat requires the
	# owner marker to name this session as the orchestrator. --force has no
	# meaning for --mark and is refused so a slip cannot widen the guard.
	if [ "$mark" = 1 ]; then
		[ "$force" = 0 ] || die "'done --mark' does not accept --force"
		if [ "$dir" != "$root" ]; then
			[ -f "$(owner_marker_for "$name")" ] || die "'$name' has no owner marker; refusing to mark it done from outside the seat"
			orch="$(sed -n 's/^orchestrator=//p' "$(owner_marker_for "$name")" | head -1)"
			current="${OPENCODE_SESSION_ID:-}"
			[ -n "$current" ] || die "OPENCODE_SESSION_ID is not set; refusing to mark '$name' done"
			[ "$orch" = "$current" ] || die "'$name' is owned by another session; refusing to mark it done"
		fi
	fi

	# Snapshot the target so unsnapshotted edits are visible to the safety gate.
	(cd "$dir" && jj status >/dev/null 2>&1) || die "cannot read '$name'; refusing"
	jj git fetch >/dev/null 2>&1 || true
	jj --ignore-working-copy log -r 'main@origin' -n 0 >/dev/null 2>&1 || die "main@origin not found; refusing"
	out="$(state_of "$name")" || die "cannot classify '$name'; refusing"
	state="${out%%$'\t'*}"
	desc="${out#*$'\t'}"
	case "$state" in
	unpushed)
		print_commits "$name"
		die "'$name' has unpushed work; push or discard it first"
		;;
	conflict)
		print_commits "$name"
		die "'$name' has a conflict; resolve it first"
		;;
	in-flight)
		if ! pr="$(pr_safe "$name" 0)"; then die "'$name' is not finished: $pr"; fi
		;;
	empty | merged)
		if ! pr="$(pr_safe "$name" 1)"; then die "'$name' is not finished: $pr"; fi
		;;
	*) die "cannot classify '$name'; refusing" ;;
	esac

	# --mark is the in-TUI path: the OpenCode TUI itself holds the directory, so
	# liveness cannot be a refusal there. gc waits for the process to exit.
	if [ "$force" = 0 ] && [ "$mark" = 0 ]; then
		ws_live "$dir" && die "'$name' still has a live process; close it first, or --force"
		ws_session_recent "$dir" && die "'$name' has a recent OpenCode session; use --mark or --force"
	fi
	bookmark_done "$name"
	if [ "$mark" = 1 ]; then
		[ -f "$(wait_marker_for "$name")" ] && rip "$(wait_marker_for "$name")"
		[ -f "$(owner_marker_for "$name")" ] && rip "$(owner_marker_for "$name")"
		printf '%s\n%s\n%s\n' "$(date +%s)" "$state" "${desc:-}" >"$(done_marker_for "$name")"
		info "marked '$name' done ($state); close its Rex tab, then 'jjseat gc' will reclaim it"
		return 0
	fi
	[ -f "$(wait_marker_for "$name")" ] && rip "$(wait_marker_for "$name")"
	[ -f "$(owner_marker_for "$name")" ] && rip "$(owner_marker_for "$name")"
	[ -f "$(done_marker_for "$name")" ] && rip "$(done_marker_for "$name")"
	jj workspace forget "$name"
	[ -d "$dir" ] && rip "$dir"
	info "forgot '$name' and sent $dir to the graveyard; list the entry with '(cd $base && rip -s)', then restore with 'rip -u <graveyard path>'"
}

cmd_gc() {
	local dry=0 force=0 name dir state desc marker now age_limit wait_reason wait_created wait_days out pr
	local missing_remove=0
	while [ "$#" -gt 0 ]; do
		case "$1" in
		--dry-run)
			dry=1
			shift
			;;
		--force)
			force=1
			shift
			;;
		-*) die "unknown flag $1" ;;
		*) die "unexpected argument $1" ;;
		esac
	done
	if [ "${JJSEAT_GC_MISSING:-keep}" = remove ]; then missing_remove=1; fi
	now="$(date +%s)"
	if [ "$dry" = 0 ]; then
		jj git fetch >/dev/null 2>&1 || true
	fi
	jj --ignore-working-copy log -r 'main@origin' -n 0 >/dev/null 2>&1 || die "main@origin not found; skipping"
	while IFS= read -r name; do
		[ "$name" = default ] && continue
		dir="$(ws_root_for "$name")"
		if [ -z "$dir" ]; then
			info "keeping '$name' (unknown root)"
			continue
		fi
		case "$dir/" in
		"$base/"*) ;;
		*) continue ;;
		esac
		[ "$dir" = "$root" ] && continue
		if [ ! -d "$dir" ]; then
			# A missing directory can be transient (mount outage, moved seat),
			# so this branch is conservative: every normal hold still applies,
			# a missing parent is treated as a mount symptom, and removal needs
			# --force or JJSEAT_GC_MISSING=remove. Never rip a marker before the
			# workspace is forgotten: a failed forget must leave the owner claim.
			if [ ! -d "$(dirname "$dir")" ]; then
				info "keeping '$name' (parent directory missing)"
				continue
			fi
			if [ -f "$(wait_marker_for "$name")" ]; then
				info "keeping '$name' (parked; directory missing)"
				continue
			fi
			if owner_hold "$name"; then
				info "keeping '$name' (owner session unarchived; directory missing)"
				continue
			fi
			if ! out="$(state_of "$name")"; then
				info "keeping '$name' (cannot classify; directory missing)"
				continue
			fi
			state="${out%%$'\t'*}"
			desc="${out#*$'\t'}"
			case "$state" in
			unpushed | in-flight | conflict)
				info "keeping '$name' ($state; directory missing)"
				continue
				;;
			esac
			ws_live "$dir" && {
				info "keeping '$name' (live process; directory missing)"
				continue
			}
			ws_session_live "$dir" && {
				info "keeping '$name' (live session; directory missing)"
				continue
			}
			ws_session_recent "$dir" && {
				info "keeping '$name' (recent session; directory missing)"
				continue
			}
			if ! pr="$(pr_safe "$name" 1)"; then
				info "keeping '$name' ($pr; directory missing)"
				continue
			fi
			if [ "$force" = 0 ] && [ "$missing_remove" = 0 ]; then
				info "keeping '$name' (directory missing; pass --force or set JJSEAT_GC_MISSING=remove)"
				continue
			fi
			if [ "$dry" = 1 ]; then
				info "would forget '$name' (directory missing)"
			else
				jj workspace forget "$name"
				[ -f "$(done_marker_for "$name")" ] && rip "$(done_marker_for "$name")"
				[ -f "$(wait_marker_for "$name")" ] && rip "$(wait_marker_for "$name")"
				[ -f "$(owner_marker_for "$name")" ] && rip "$(owner_marker_for "$name")"
				info "forgot '$name' (directory missing; forced)"
			fi
			continue
		fi
		marker="$(wait_marker_for "$name")"
		if [ -f "$marker" ]; then
			wait_reason="$(sed -n '1p' "$marker")"
			wait_created="$(sed -n '2p' "$marker")"
			case "$wait_created" in '' | *[!0-9]*) wait_created=0 ;; esac
			wait_days=$(((now - wait_created) / 86400))
			info "keeping '$name' (parked: ${wait_reason:-(no reason)})"
			[ "$wait_days" -ge "$wait_stale_days" ] && info "'$name' has waited $wait_days days"
			continue
		fi
		if ! out="$(state_of "$name")"; then
			info "keeping '$name' (cannot classify)"
			continue
		fi
		state="${out%%$'\t'*}"
		desc="${out#*$'\t'}"
		case "$state" in
		unpushed)
			info "keeping '$name' (unpushed work)"
			continue
			;;
		in-flight)
			info "keeping '$name' (in-flight PR)"
			continue
			;;
		conflict)
			info "keeping '$name' (conflict)"
			continue
			;;
		empty | merged) ;;
		*)
			info "keeping '$name' (state $state)"
			continue
			;;
		esac
		ws_live "$dir" && {
			info "keeping '$name' (live process)"
			continue
		}
		owner_hold "$name" && {
			info "keeping '$name' (owner session unarchived)"
			continue
		}
		if [ -f "$(done_marker_for "$name")" ]; then
			if ! pr="$(pr_safe "$name" 1)"; then
				info "keeping '$name' ($pr)"
				continue
			fi
			ws_session_live "$dir" && {
				info "keeping '$name' (live session)"
				continue
			}
			ws_session_recent "$dir" && {
				info "keeping '$name' (recent session)"
				continue
			}
			if [ "$state" = empty ] && [ -z "$desc" ]; then
				age_limit="$gc_empty_age"
			else
				age_limit="$gc_age"
			fi
			ws_touched_since "$dir" "$((now - age_limit))" && {
				info "keeping '$name' (recent activity)"
				continue
			}
			if [ "$dry" = 1 ]; then
				info "would forget '$name' (done marker, no live process)"
			else
				jj workspace forget "$name"
				rip "$dir"
				[ -f "$(done_marker_for "$name")" ] && rip "$(done_marker_for "$name")"
				[ -f "$(wait_marker_for "$name")" ] && rip "$(wait_marker_for "$name")"
				[ -f "$(owner_marker_for "$name")" ] && rip "$(owner_marker_for "$name")"
				info "forgot '$name' (done marker, no live process)"
			fi
			continue
		fi
		ws_session_live "$dir" && {
			info "keeping '$name' (live session)"
			continue
		}
		ws_session_recent "$dir" && {
			info "keeping '$name' (recent session)"
			continue
		}
		if [ "$state" = empty ] && [ -z "$desc" ]; then
			age_limit="$gc_empty_age"
		else
			age_limit="$gc_age"
		fi
		ws_touched_since "$dir" "$((now - age_limit))" && {
			info "keeping '$name' (recent activity)"
			continue
		}
		if ! pr="$(pr_safe "$name" 1)"; then
			info "keeping '$name' ($pr)"
			continue
		fi
		if [ "$dry" = 1 ]; then
			info "would forget '$name' ($state)"
		else
			jj workspace forget "$name"
			rip "$dir"
			[ -f "$(wait_marker_for "$name")" ] && rip "$(wait_marker_for "$name")"
			[ -f "$(owner_marker_for "$name")" ] && rip "$(owner_marker_for "$name")"
			info "forgot '$name' ($state)"
		fi
	done < <(ws_names)
}

cmd_wait() {
	local name reason marker dir=""
	while [ "$#" -gt 0 ]; do
		case "$1" in
		--dir)
			shift
			[ "$#" -gt 0 ] || die "--dir needs a path"
			dir="$1"
			shift
			;;
		*) break ;;
		esac
	done
	reason="$*"
	if [ -n "$dir" ]; then
		name="$(name_for_dir "$dir")" || die "not inside a registered workspace: $dir"
	else
		name="$(current_name)" || die "not inside a registered workspace"
	fi
	[ "$name" = default ] && die "the primary checkout is not a seat"
	dir="$(ws_root_for "$name")"
	[ -n "$dir" ] || die "cannot resolve the directory of '$name'; refusing"
	case "$dir/" in
	"$base/"*) ;;
	*) die "'$name' lives outside $base; refusing" ;;
	esac
	marker="$(wait_marker_for "$name")"
	printf '%s\n%s\n' "${reason:-(no reason given)}" "$(date +%s)" >"$marker"
	info "parked '$name': ${reason:-(no reason given)}"
}

cmd_go() {
	local name dir marker
	name="$(current_name)" || die "not inside a registered workspace"
	[ "$name" = default ] && die "the primary checkout is not a seat"
	dir="$(ws_root_for "$name")"
	[ -n "$dir" ] || die "cannot resolve the directory of '$name'; refusing"
	case "$dir/" in
	"$base/"*) ;;
	*) die "'$name' lives outside $base; refusing" ;;
	esac
	marker="$(wait_marker_for "$name")"
	[ -f "$marker" ] || die "'$name' is not parked"
	rip "$marker"
	info "released '$name'"
}

cmd_rm() {
	local force=0 name="" dir
	while [ "$#" -gt 0 ]; do
		case "$1" in
		--force)
			force=1
			shift
			;;
		-*) die "unknown flag $1" ;;
		*)
			name="$1"
			shift
			;;
		esac
	done
	[ "$force" = 1 ] || die "rm discards work; pass --force"
	[ -n "$name" ] || die "workspace name is required"
	[ "$name" = default ] && die "the primary checkout cannot be removed"
	ws_exists "$name" || die "no workspace named '$name'"
	dir="$(ws_root_for "$name")"
	[ -n "$dir" ] || die "cannot resolve the directory of '$name'; refusing"
	case "$dir/" in
	"$base/"*) ;;
	*) die "'$name' lives outside $base; refusing" ;;
	esac
	[ "$dir" = "$root" ] && die "'$name' is the current workspace; leave it first"
	[ -d "$dir" ] || die "workspace directory is missing: $dir"
	ws_live "$dir" && die "'$name' still has a live process; close it first"
	info "DISCARDS WORK: removing '$name' and sending $dir to the graveyard"
	[ -f "$(wait_marker_for "$name")" ] && rip "$(wait_marker_for "$name")"
	[ -f "$(owner_marker_for "$name")" ] && rip "$(owner_marker_for "$name")"
	[ -f "$(done_marker_for "$name")" ] && rip "$(done_marker_for "$name")"
	jj workspace forget "$name"
	rip "$dir"
	info "forgot '$name'; list the entry with '(cd $base && rip -s)', then restore with 'rip -u <graveyard path>'"
}

sub="${1:-}"
[ -n "$sub" ] || die "usage: jjseat new [--no-exec] [name] | open [--no-exec] [--force] <name> | title [--dir <path>] [--no-window] <text> | session-dir <id> | primary | spawn <task> --brief <path> [--report <path>] [--agent <id>] | workers [--json | --short] [--orchestrator <session-id>] | tell <workspace> <message...> | tell-orchestrator [--dry-run] <workspace> <message...> | report [--dry-run] <workspace> [message...] | block | ls | done [--mark] | rm --force <name> | gc [--dry-run] [--force] | wait [--dir <path>] [reason...] | go"
shift || true
case "$sub" in
new) cmd_new "$@" ;;
open) cmd_open "$@" ;;
title) cmd_title "$@" ;;
session-dir) cmd_session_dir "$@" ;;
primary) cmd_primary "$@" ;;
spawn) cmd_spawn "$@" ;;
workers) cmd_workers "$@" ;;
tell) cmd_tell "$@" ;;
tell-orchestrator) cmd_tell_orchestrator "$@" ;;
report) cmd_report "$@" ;;
block) cmd_block "$@" ;;
ls | list) cmd_ls "$@" ;;
done) cmd_done "$@" ;;
rm) cmd_rm "$@" ;;
gc) cmd_gc "$@" ;;
wait) cmd_wait "$@" ;;
go) cmd_go "$@" ;;
*) die "unknown subcommand '$sub'" ;;
esac
