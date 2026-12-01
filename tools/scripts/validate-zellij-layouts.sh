#!/usr/bin/env bash
set -euo pipefail

# Validate that every zellij layout KDL defined in Nix parses correctly.
# `zellij setup --check` only validates config.kdl, so broken layouts would
# otherwise ship silently and produce sessions with no panes.
#
# The evaluation and the parse are separate steps so a failure names its cause:
# an eval error, a missing formatter and invalid KDL all used to collapse into
# the same "failed KDL parse validation" line.

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$REPO_ROOT"

# kdlfmt comes from the devShell (flake-parts/dev.nix). A caller outside it,
# such as jjpush's advisory hook run, gets the pinned formatter by re-entering
# the shell instead of fetching a registry nixpkgs copy or skipping the check.
if ! command -v kdlfmt >/dev/null 2>&1; then
	if [[ -n "${ZELLIJ_LAYOUT_VALIDATE_IN_DEVSHELL:-}" ]]; then
		echo "ERROR: kdlfmt is missing from the devShell" >&2
		exit 1
	fi
	export ZELLIJ_LAYOUT_VALIDATE_IN_DEVSHELL=1
	# CI=1 suppresses the shellHook's prek install: this is a check, not an
	# interactive shell, and the colocated repo's hooks are not its concern.
	CI=1 exec nix develop "$REPO_ROOT" --command bash "$REPO_ROOT/tools/scripts/validate-zellij-layouts.sh"
fi

for layout in default rust; do
	if ! kdl=$(nix eval --raw \
		'.#nixosConfigurations.m920q.config.home-manager.users.schausberger.programs.zellij.layouts.'"$layout"); then
		echo "ERROR: could not evaluate zellij layout '$layout'" >&2
		exit 1
	fi
	if ! printf '%s' "$kdl" | kdlfmt format - >/dev/null; then
		echo "ERROR: zellij layout '$layout' is not valid KDL" >&2
		exit 1
	fi
done

echo "zellij layouts parse correctly"
