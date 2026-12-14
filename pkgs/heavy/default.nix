# One heavy slot per host. `nix build`, `nix flake check`, the package
# instantiation eval, `namaka` and `prek` (it runs namaka) each fork an
# evaluator with a multi-GB address space; on the m920q the kernel OOM log shows
# eight such `nix` clients killed in two days while other agents kept working.
# This wrapper serializes them behind one `flock` slot, and on the m920q it adds
# a `MemoryMax` scope so a runaway evaluation is contained instead of pushing
# the host into swap. Light commands (`nix fmt`, edits, reads, `jj`) stay
# outside the slot; wrapping them would serialize work the host can absorb.
{
  writeShellApplication,
  coreutils,
  systemd,
  util-linux,
}:
writeShellApplication {
  name = "heavy";
  runtimeInputs = [
    coreutils
    systemd
    util-linux
  ];
  text = ''
    set -euo pipefail

    if [ "$#" -eq 0 ]; then
      echo "usage: heavy <command...>" >&2
      echo "one heavy slot per host; HEAVY_TIMEOUT seconds (default 1800)" >&2
      exit 2
    fi

    # A nested call already runs inside the slot and, on the m920q, inside the
    # memory scope; waiting on either again would hold the caller's own lock
    # until HEAVY_TIMEOUT. Pass it straight through.
    if [ "''${HEAVY_SLOT_HELD:-}" = 1 ]; then
      exec "$@"
    fi

    runtime="''${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
    slot="$runtime/nix-heavy.slot"
    timeout="''${HEAVY_TIMEOUT:-1800}"

    # The m920q runs the homelab stack, the agent server and its agent tool
    # shells side by side and is memory-tight at rest; containment is its
    # default. Other hosts keep the slot only, since their headroom absorbs a
    # single evaluation. HEAVY_MEMORY_MAX overrides either.
    memmax="''${HEAVY_MEMORY_MAX:-}"
    if [ -z "$memmax" ] && [ "$(uname -n)" = m920q ]; then
      memmax=6G
    fi

    exec 9>"$slot"
    if ! flock -w "$timeout" 9; then
      printf 'heavy: waited %ss for the host slot; refusing (another heavy command runs)\n' "$timeout" >&2
      exit 75
    fi
    printf 'heavy: slot acquired\n' >&2
    export HEAVY_SLOT_HELD=1

    if [ -n "$memmax" ] && [ "$memmax" != 0 ]; then
      # The scope bounds this command and its children. Builds run in the Nix
      # daemon's cgroup, which this deliberately does not touch; evaluation is
      # the process the OOM log shows.
      exec systemd-run --user --scope -q -p "MemoryMax=$memmax" -- "$@"
    fi
    exec "$@"
  '';
}
