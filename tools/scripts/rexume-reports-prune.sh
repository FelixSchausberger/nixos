#!/usr/bin/env bash
# Remove report directories for archived Rexume tasks after a grace period.
#
# Reports live under the Rexume state directory, outside every jj workspace, so
# a collected report survives its worker's checkout. `rexume export` is the
# authority for the retention window: an archived task entity carries
# `archived_at` in milliseconds, and an open task has no archive time. Open
# tasks are never pruned, an unknown time is left alone, and a directory with
# no matching task is kept. The only path touched is <reports>/<task-id>; the
# rest of the Rexume state stays intact.
#
# Usage: rexume-reports-prune REXUME REPORTS_DIR [GRACE_DAYS]
set -euo pipefail

rexume=${1:?usage: rexume-reports-prune REXUME REPORTS_DIR [GRACE_DAYS]}
reports=${2:?usage: rexume-reports-prune REXUME REPORTS_DIR [GRACE_DAYS]}
grace=${3:-${REXUME_REPORT_GRACE_DAYS:-14}}

case $grace in
'' | *[!0-9]*) grace=14 ;;
esac

[ -d "$reports" ] || exit 0

now=$(date +%s)
# Task ids are UUIDs. Anything outside that flat alphabet is not a path this
# script owns.
"$rexume" export |
	jq -r 'select(.record == "entity" and .type == "task" and .archived_at != null) | [.id, .archived_at] | @tsv' |
	while IFS=$'\t' read -r id archived_ms; do
		case $id in
		'' | *[!A-Za-z0-9._-]*) continue ;;
		esac
		case $archived_ms in
		'' | *[!0-9]*) continue ;;
		esac
		# An archived task without a recorded archive time is kept: deleting on a
		# missing fact would age out a report for a task whose lifecycle is unclear.
		archived=$((archived_ms / 1000))
		[ "$archived" -gt 0 ] || continue
		[ $((now - archived)) -ge $((grace * 86400)) ] || continue
		dir=$reports/$id
		[ -d "$dir" ] || continue
		if [ -L "$dir" ]; then
			continue
		fi
		command rm -rf -- "$dir"
		printf 'rexume-reports-prune: removed %s (archived %s days ago)\n' \
			"$dir" "$(((now - archived) / 86400))"
	done
