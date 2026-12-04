#!/usr/bin/env bash
# Fixture test for rexume-reports-prune.sh. Runs in a throwaway directory and
# covers the retention boundary, ignored paths, a missing archive time and
# malformed or traversing task ids.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
prune=$here/rexume-reports-prune.sh
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

fail() {
	printf 'FAIL: %s\n' "$*" >&2
	exit 1
}

base=$work/base
reports=$work/reports
target=$work/target
mkdir -p "$base" "$reports" "$target"
printf 'keep\n' >"$target/kept.txt"
now=$(date +%s)

jq -n --argjson now "$now" '{
  version: 2,
  tasks: [
    {id: "open", status: "open", updated: $now},
    {id: "done-task", status: "done", updated: $now},
    {id: "archived-now", status: "archived", updated: $now},
    {id: "archived-old", status: "archived", updated: ($now - 15 * 86400)},
    {id: "archived-edge", status: "archived", updated: ($now - 14 * 86400 - 5)},
    {id: "future", status: "archived", updated: ($now + 86400)},
    {id: "zero", status: "archived", updated: 0},
    {id: "../escape", status: "archived", updated: ($now - 15 * 86400)},
    {id: "archived-link", status: "archived", updated: ($now - 15 * 86400)}
  ]
}' >"$base/tasks.json"

for id in open done-task archived-now archived-old archived-edge future zero; do
	mkdir -p "$reports/$id"
	printf 'report\n' >"$reports/$id/worker.md"
done
mkdir -p "$reports/foreign"
printf 'report\n' >"$reports/foreign/worker.md"
mkdir -p "$work/escape"
printf 'keep\n' >"$work/escape/kept.txt"
ln -s "$target" "$reports/archived-link"

bash "$prune" "$base/tasks.json" "$reports" 14 >"$work/log"

[ -d "$reports/open" ] || fail "open task report removed"
[ -d "$reports/done-task" ] || fail "done task report removed"
[ -d "$reports/archived-now" ] || fail "fresh archived report removed"
if [ -d "$reports/archived-edge" ]; then
	fail "archived report past the edge kept"
fi
if [ -d "$reports/archived-old" ]; then
	fail "old archived report kept"
fi
[ -d "$reports/future" ] || fail "future archived report removed"
[ -d "$reports/zero" ] || fail "archived report without a time removed"
[ -d "$reports/foreign" ] || fail "unknown report removed"
[ -f "$work/escape/kept.txt" ] || fail "path traversal task removed a file"
[ -f "$target/kept.txt" ] || fail "symlinked report removed its target"
[ -L "$reports/archived-link" ] || fail "symlinked report entry removed"

# Missing inputs are no-ops.
bash "$prune" "$work/missing.json" "$reports" 14 >/dev/null
bash "$prune" "$base/tasks.json" "$work/missing-reports" 14 >/dev/null

printf 'rexume-reports-prune: ok\n'
