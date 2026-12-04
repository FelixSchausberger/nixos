#!/usr/bin/env bash
# Remove report directories for archived tasks after a grace period.
#
# Reports live under the Rexume state directory, outside every jj workspace, so
# a collected report survives its worker's checkout. The task store is the
# authority for the retention window: `updated` is the archive time. Open and
# done tasks are never pruned, an unknown time is left alone, and a directory
# with no matching task is kept. The only path touched is <reports>/<task-id>;
# the rest of the Rexume state stays intact.
#
# Usage: rexume-reports-prune TASKS_JSON REPORTS_DIR [GRACE_DAYS]
set -euo pipefail

tasks=${1:?usage: rexume-reports-prune TASKS_JSON REPORTS_DIR [GRACE_DAYS]}
reports=${2:?usage: rexume-reports-prune TASKS_JSON REPORTS_DIR [GRACE_DAYS]}
grace=${3:-${ROOKERY_REPORT_GRACE_DAYS:-14}}

case $grace in
'' | *[!0-9]*) grace=14 ;;
esac

[ -f "$tasks" ] || exit 0
[ -d "$reports" ] || exit 0

now=$(date +%s)
# A task id is a flat slug; anything else is not a path this script owns.
jq -r '.tasks[]? | select(.status == "archived") | [.id, (.updated // 0)] | @tsv' "$tasks" |
	while IFS=$'\t' read -r id updated; do
		case $id in
		'' | *[!A-Za-z0-9._-]*) continue ;;
		esac
		case $updated in
		'' | *[!0-9]*) continue ;;
		esac
		# An archived task without a recorded archive time is kept: deleting on a
		# missing fact would age out a report for a task whose lifecycle is unclear.
		[ "$updated" -gt 0 ] || continue
		[ $((now - updated)) -ge $((grace * 86400)) ] || continue
		dir=$reports/$id
		[ -d "$dir" ] || continue
		if [ -L "$dir" ]; then
			continue
		fi
		command rm -rf -- "$dir"
		printf 'rexume-reports-prune: removed %s (archived %s days ago)\n' \
			"$dir" "$(((now - updated) / 86400))"
	done
