#!/usr/bin/env bash
# Unit test for forbid-corporate-strings.sh.
#
# Pins the fail-closed contract: hits in file contents, file paths, and
# pushed-text files exit 1 with matching runs redacted from reported paths;
# secrets/** is skipped; missing or broken ripgrep exits 2 instead of reading
# as clean.
#
# Probes are assembled at runtime from fragments so this file scans clean.
# Diagnostics never echo probe text.
#
# Exit codes: 0 = all scenarios passed, 1 = assertion failed
set -euo pipefail

script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
under_test="$script_dir/forbid-corporate-strings.sh"
bash_bin=$(command -v bash)

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

failures=0
ok() { echo "ok   $1"; }
fail() {
	echo "FAIL $1" >&2
	failures=$((failures + 1))
}

# Blocked identifier and canary term, split so this file itself scans clean.
probe=$(printf '%s%s' 'freq' 'uentis')
canary=$(printf '%s%s' 'nixos-priva' 'te-layer-canary-7c41e9')

run_guard() { # $1 = working dir, rest = guard arguments
	local dir=$1
	shift
	rc=0
	out="$(cd "$dir" && "$bash_bin" "$under_test" "$@" 2>&1)" || rc=$?
}

run_guard_with_path() { # $1 = working dir, $2 = PATH, rest = guard arguments
	local dir=$1 path=$2
	shift 2
	rc=0
	out="$(cd "$dir" && PATH="$path" "$bash_bin" "$under_test" "$@" 2>&1)" || rc=$?
}

mkdir -p \
	"$tmp/clean" \
	"$tmp/content" \
	"$tmp/path/$probe" \
	"$tmp/canary" \
	"$tmp/secretstree/secrets" \
	"$tmp/stub-bin" \
	"$tmp/stub-files-fail" \
	"$tmp/stub-stdin-fail"

printf 'benign content\n' >"$tmp/clean/readme.txt"
printf 'reveal %s here\n' "$probe" >"$tmp/content/leak.txt"
printf 'benign content\n' >"$tmp/path/$probe/note.txt"
printf '%s\n' "$canary" >"$tmp/canary/hit.txt"
printf '%s\n' "$probe" >"$tmp/secretstree/secrets/secrets.yaml"
printf 'benign content\n' >"$tmp/secretstree/secrets/$probe.txt"
printf 'feat: %s\n' "$probe" >"$tmp/msg-hit"
printf 'feat: add widget\n' >"$tmp/msg-clean"

run_guard "$tmp/clean"
if [[ $rc -eq 0 ]]; then
	ok "clean tree exits 0"
else
	fail "clean tree exits 0 (rc=$rc)"
fi

run_guard "$tmp/content"
if [[ $rc -ne 1 ]]; then
	fail "content hit exits 1 (rc=$rc)"
elif [[ "$out" != *"leak.txt"* ]]; then
	fail "content hit reports the file name"
elif [[ "$out" == *"$probe"* ]]; then
	fail "content hit leaks probe text"
else
	ok "content hit exits 1 with the file name only"
fi

run_guard "$tmp/path"
if [[ $rc -ne 1 ]]; then
	fail "path hit exits 1 (rc=$rc)"
elif [[ "$out" != *"[redacted]"* ]]; then
	fail "path hit redacts the identifier"
elif [[ "$out" == *"$probe"* ]]; then
	fail "path hit leaks probe text"
else
	ok "path hit exits 1 with the identifier redacted"
fi

run_guard "$tmp/canary"
if [[ $rc -ne 1 ]]; then
	fail "canary hit exits 1 (rc=$rc)"
elif [[ "$out" != *"hit.txt"* ]]; then
	fail "canary hit reports the file name"
elif [[ "$out" == *"$canary"* ]]; then
	fail "canary hit leaks probe text"
else
	ok "canary-term hit exits 1 without leaking probe text"
fi

run_guard "$tmp/secretstree"
if [[ $rc -eq 0 ]]; then
	ok "secrets/** content hit is skipped"
else
	fail "secrets/** content hit is skipped (rc=$rc)"
fi

run_guard "$tmp/clean" --text "$tmp/msg-hit"
if [[ $rc -ne 1 ]]; then
	fail "pushed-text hit exits 1 (rc=$rc)"
elif [[ "$out" != *"pushed text"* ]]; then
	fail "pushed-text hit reports the text label"
elif [[ "$out" == *"$probe"* ]]; then
	fail "pushed-text hit leaks probe text"
else
	ok "pushed-text hit exits 1 without leaking probe text"
fi

run_guard "$tmp/clean" --text "$tmp/msg-clean"
if [[ $rc -eq 0 ]]; then
	ok "clean pushed text exits 0"
else
	fail "clean pushed text exits 0 (rc=$rc)"
fi

run_guard_with_path "$tmp/clean" ""
if [[ $rc -eq 2 ]]; then
	ok "missing rg exits 2"
else
	fail "missing rg exits 2 (rc=$rc)"
fi

cat >"$tmp/stub-bin/rg" <<STUB
#!$bash_bin
exit 2
STUB
chmod +x "$tmp/stub-bin/rg"

run_guard_with_path "$tmp/clean" "$tmp/stub-bin:$PATH"
if [[ $rc -eq 2 ]]; then
	ok "failing rg exits 2"
else
	fail "failing rg exits 2 (rc=$rc)"
fi

# Content scan succeeds with no match; the path-listing call fails.
cat >"$tmp/stub-files-fail/rg" <<STUB
#!$bash_bin
for arg in "\$@"; do
	if [[ "\$arg" == --files ]]; then
		exit 2
	fi
done
exit 1
STUB
chmod +x "$tmp/stub-files-fail/rg"

run_guard_with_path "$tmp/clean" "$tmp/stub-files-fail:$PATH"
if [[ $rc -eq 2 ]]; then
	ok "failing --files rg exits 2"
else
	fail "failing --files rg exits 2 (rc=$rc)"
fi

# Content scan and path listing succeed; the stdin path-filter call fails.
cat >"$tmp/stub-stdin-fail/rg" <<STUB
#!$bash_bin
for arg in "\$@"; do
	if [[ "\$arg" == --files ]]; then
		echo ./readme.txt
		exit 0
	fi
done
for arg in "\$@"; do
	if [[ "\$arg" == -l ]]; then
		exit 1
	fi
done
exit 2
STUB
chmod +x "$tmp/stub-stdin-fail/rg"

run_guard_with_path "$tmp/clean" "$tmp/stub-stdin-fail:$PATH"
if [[ $rc -eq 2 ]]; then
	ok "failing stdin path-filter rg exits 2"
else
	fail "failing stdin path-filter rg exits 2 (rc=$rc)"
fi

run_guard "$tmp/clean" --text "$tmp/missing-text-file"
if [[ $rc -eq 2 ]]; then
	ok "missing text file exits 2"
else
	fail "missing text file exits 2 (rc=$rc)"
fi

if [[ $(id -u) -ne 0 ]]; then
	printf 'feat: add widget\n' >"$tmp/unreadable"
	chmod 000 "$tmp/unreadable"
	run_guard "$tmp/clean" --text "$tmp/unreadable"
	chmod 600 "$tmp/unreadable"
	if [[ $rc -eq 2 ]]; then
		ok "unreadable text file exits 2"
	else
		fail "unreadable text file exits 2 (rc=$rc)"
	fi
fi

if [[ $failures -gt 0 ]]; then
	echo "$failures scenario(s) failed" >&2
	exit 1
fi
