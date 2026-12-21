#!/usr/bin/env bash
# Employer identifiers are never public-tree material: the work git/SSH
# configuration lived in this repository for a year before the security scrub,
# and the GitHub history purge is still open. This script is the single source
# of the blocklist; the prek hook and jjpush both call it, so an entry can only
# be added or dropped in one place.
#
# The last alternative is a canary planted in the private layer that carries the
# work configuration. Any copy of that layer into this tree drags the marker
# along, so a mistake is caught even when the identifiers themselves are not on
# this list.
#
# The pattern segments are split into character classes so this file never
# spells the identifiers it forbids. Hits are reported as file names or paths
# only, with matching runs redacted, so a matched line or identifier never
# reaches a terminal scrollback or a CI log. File contents, file paths, and
# pushed-text files (commit metadata and bookmark names from jjpush) all share
# the same pattern.
#
# Usage:
#   forbid-corporate-strings.sh           scan the tree: file contents and paths
#   forbid-corporate-strings.sh --text F  scan a file of pushed commit text
set -euo pipefail

readonly pattern='freq[u]entis|b[i]tbucket|p[d]ts|sch[a]usbergerf|f[v]cs|f[a]ax10|nixos-pr[i]vate-layer-canary-7c41e9'

# sops ciphertext cannot spell an identifier, and the encrypted file is the one
# path whose content is deliberately unreadable.
readonly skip=(--glob '!secrets/**')

# Fail closed: a missing or broken ripgrep used to read as "no hits" and
# let the push through unscanned. This gate protects an identifier purge
# that is still in flight, so an unscanned tree must never look clean.
require_rg() {
	if ! command -v rg >/dev/null 2>&1; then
		echo "forbid-corporate-strings: ripgrep (rg) not found; refusing to report a clean tree" >&2
		return 2
	fi
}

emit_hits() { # $1 = label; remaining args = reported paths
	local label="$1"
	shift
	printf 'forbid-corporate-strings: %s\n' "$label" >&2
	printf '%s\n' "$@" | sed -E "s/${pattern}/[redacted]/Ig; s/^/  /" >&2
}

report() { # scan file contents (the tree or one pushed-text file)
	local label="$1"
	shift
	require_rg || return $?
	local hits rc=0
	hits="$(rg -i -l "${skip[@]}" -e "$pattern" "$@" 2>/dev/null)" || rc=$?
	if [[ $rc -gt 1 ]]; then
		echo "forbid-corporate-strings: ripgrep failed (exit $rc); refusing to report a clean tree" >&2
		return 2
	fi
	if [[ -n "$hits" ]]; then
		emit_hits "$label" "$hits"
		return 1
	fi
}

report_paths() { # $1 = label
	local label="$1"
	require_rg || return $?
	local files rc=0
	files="$(rg --files "${skip[@]}" -- . 2>/dev/null)" || rc=$?
	if [[ $rc -gt 1 ]]; then
		echo "forbid-corporate-strings: ripgrep failed (exit $rc); refusing to report a clean tree" >&2
		return 2
	fi
	[[ -n "$files" ]] || return 0
	local hits rc2=0
	hits="$(printf '%s\n' "$files" | rg -i -e "$pattern" 2>/dev/null)" || rc2=$?
	if [[ $rc2 -gt 1 ]]; then
		echo "forbid-corporate-strings: ripgrep failed (exit $rc2); refusing to report a clean tree" >&2
		return 2
	fi
	if [[ -n "$hits" ]]; then
		emit_hits "$label" "$hits"
		return 1
	fi
}

if [[ ${1:-} == --text ]]; then
	if [[ -z ${2:-} ]]; then
		echo "usage: $0 --text <file>" >&2
		exit 2
	fi
	report "blocked identifier in pushed text" -- "$2"
	exit
fi

report "blocked identifier in the tree" -- .
report_paths "blocked identifier in a file path"
