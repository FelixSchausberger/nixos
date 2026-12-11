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

reports=$work/reports
target=$work/target
mkdir -p "$reports" "$target"
printf 'keep\n' >"$target/kept.txt"
now=$(date +%s)
now_ms=$((now * 1000))

# Rexume exports JSON Lines. The prune reads archived task entities and
# ignores the header, the end record, and every other entity type.
{
	jq -cn '{record: "header", version: 1}'
	jq -cn '{record: "entity", type: "task", id: "open", archived_at: null}'
	jq -cn '{record: "entity", type: "task", id: "done-task", archived_at: null}'
	jq -cn --argjson t "$now_ms" '{record: "entity", type: "task", id: "archived-now", archived_at: $t}'
	jq -cn --argjson t "$((now_ms - 15 * 86400000))" '{record: "entity", type: "task", id: "archived-old", archived_at: $t}'
	jq -cn --argjson t "$((now_ms - 14 * 86400000 - 5000))" '{record: "entity", type: "task", id: "archived-edge", archived_at: $t}'
	jq -cn --argjson t "$((now_ms + 86400000))" '{record: "entity", type: "task", id: "future", archived_at: $t}'
	jq -cn '{record: "entity", type: "task", id: "zero", archived_at: 0}'
	jq -cn --argjson t "$((now_ms - 15 * 86400000))" '{record: "entity", type: "task", id: "../escape", archived_at: $t}'
	jq -cn --argjson t "$((now_ms - 15 * 86400000))" '{record: "entity", type: "task", id: "archived-link", archived_at: $t}'
	jq -cn --argjson t "$((now_ms - 15 * 86400000))" '{record: "entity", type: "restore", id: "archived-old", archived_at: $t}'
	jq -cn '{record: "end", entities: 10}'
} >"$work/export.jsonl"

cat >"$work/rexume" <<EOF
#!/bin/sh
cat "$work/export.jsonl"
EOF
chmod +x "$work/rexume"

printf '#!/bin/sh\nexit 0\n' >"$work/rexume-empty"
chmod +x "$work/rexume-empty"

for id in open done-task archived-now archived-old archived-edge future zero; do
	mkdir -p "$reports/$id"
	printf 'report\n' >"$reports/$id/worker.md"
done
mkdir -p "$reports/foreign"
printf 'report\n' >"$reports/foreign/worker.md"
mkdir -p "$work/escape"
printf 'keep\n' >"$work/escape/kept.txt"
ln -s "$target" "$reports/archived-link"

bash "$prune" "$work/rexume" "$reports" 14 >"$work/log"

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

# An empty export and a missing reports directory are no-ops.
bash "$prune" "$work/rexume-empty" "$reports" 14 >/dev/null
bash "$prune" "$work/rexume" "$work/missing-reports" 14 >/dev/null

printf 'rexume-reports-prune: ok\n'
