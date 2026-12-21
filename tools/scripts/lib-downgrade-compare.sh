# shellcheck shell=bash
# Shared version-downgrade predicate for guard-downgrades.sh (interactive
# deploy path, blocks) and detect-downgrades.sh (comin post-deploy path,
# reports). Single implementation so both paths classify identically.
#
# Usage: is_downgrade OLD_VERSION NEW_VERSION  (exit 0 = genuine regression)
#
# Rules, in order:
#   multi-version closure lines -> first (lowest) version per side
#   git-ref suffixes           -> stripped before comparing ("0.0.0+rev=<ref>":
#                                 nixpkgs tree-sitter grammars; the ref is
#                                 opaque while the numeric base still regresses
#                                 normally)
#   systemd unit-type suffixes -> stripped before comparing ("<hash>.target" ->
#                                 "<hash>.service" is the same generated unit
#                                 in another unit type, not a version change)
#   equal versions             -> not a downgrade
#   non-version sentinels      -> never a downgrade (diff-closures marks package
#                                 additions as "∅ → v" and removals as "v → ε";
#                                 sort -V ranks those symbols below any number,
#                                 which would otherwise report every removal as
#                                 a downgrade)
#   git short revs             -> never a downgrade (opaque identifiers: version
#                                 sort ranks them lexically, flagging forward
#                                 lock bumps as downgrades; requiring an [a-f]
#                                 letter keeps pure-decimal versions such as
#                                 dates and build ids on the normal path).
#                                 This subsumes the old per-package iris exemption.
#   date-based versions        -> compare the calendar date prefix; an equal
#                                 date with an opaque commit pin
#                                 ("2026-12-20-d9656a7" -> "2026-12-20-a5920c9")
#                                 stays silent, an older date still reports
#   otherwise                  -> sort -V comparison (newest sorts last)

is_downgrade() {
	local old_v=$1 new_v=$2
	# One name can appear with several versions when the closure carries more
	# than one build of it (Nextcloud's plain and -with-apps outputs are the
	# common case here). diff-closures lists them comma-separated and sorted;
	# compare the lowest of each side, the version that regressed first.
	old_v="${old_v%%, *}"
	new_v="${new_v%%, *}"
	# sort -V ranks ref suffixes lexically (b7f1d68 < f435b0b), which would
	# flag an ordinary grammar bump as a regression; compare the numeric
	# base instead so 1.2.3+rev=x -> 1.2.2+rev=y still reports.
	old_v="${old_v%%+rev=*}"
	new_v="${new_v%%+rev=*}"
	# The same generated unit can change systemd unit type between
	# generations (<hash>.target -> <hash>.service); compare the stem so the
	# unit-type suffix is not mistaken for version ordering.
	case "$old_v" in
	*.service | *.socket | *.target | *.timer | *.mount | *.automount | *.path | *.slice | *.scope | *.swap | *.device | *.busname)
		old_v="${old_v%.*}"
		;;
	esac
	case "$new_v" in
	*.service | *.socket | *.target | *.timer | *.mount | *.automount | *.path | *.slice | *.scope | *.swap | *.device | *.busname)
		new_v="${new_v%.*}"
		;;
	esac
	[[ "$new_v" == "$old_v" ]] && return 1
	[[ "$old_v" =~ ^[0-9] && "$new_v" =~ ^[0-9] ]] || return 1
	if [[ "$old_v" =~ ^[0-9a-f]{7,40}$ && "$old_v" =~ [a-f] ]] ||
		[[ "$new_v" =~ ^[0-9a-f]{7,40}$ && "$new_v" =~ [a-f] ]]; then
		return 1
	fi
	# Date-based snapshots (niri-unstable: 2026-12-20-d9656a7) carry an
	# opaque commit pin after the calendar date. sort -V compares that pin
	# lexically and calls forward bumps regressions; compare the date and
	# strip a commit pin on an equal date, while an older date still reports.
	local old_date="" new_date="" old_rest="" new_rest=""
	if [[ "$old_v" =~ ^([0-9]{4})-?([0-9]{2})-?([0-9]{2})([-+].*)?$ ]]; then
		old_date="${BASH_REMATCH[1]}-${BASH_REMATCH[2]}-${BASH_REMATCH[3]}"
		old_rest="${BASH_REMATCH[4]:-}"
	fi
	if [[ "$new_v" =~ ^([0-9]{4})-?([0-9]{2})-?([0-9]{2})([-+].*)?$ ]]; then
		new_date="${BASH_REMATCH[1]}-${BASH_REMATCH[2]}-${BASH_REMATCH[3]}"
		new_rest="${BASH_REMATCH[4]:-}"
	fi
	if [[ -n "$old_date" && -n "$new_date" ]]; then
		if [[ "$old_date" != "$new_date" ]]; then
			[[ "$new_date" < "$old_date" ]]
			return
		fi
		if [[ "$old_rest" =~ ^-g?[0-9a-f]{7,40}$ && "$old_rest" =~ [a-f] ]]; then
			old_rest=""
		fi
		if [[ "$new_rest" =~ ^-g?[0-9a-f]{7,40}$ && "$new_rest" =~ [a-f] ]]; then
			new_rest=""
		fi
		[[ "$old_rest" == "$new_rest" ]] && return 1
		old_v="${old_date}${old_rest}"
		new_v="${new_date}${new_rest}"
	fi
	[[ "$(printf '%s\n%s\n' "$old_v" "$new_v" | sort -V | head -n1)" == "$new_v" ]]
}
