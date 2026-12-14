# Justfile for NixOS and Niri development workflows
# Use `just --list` to see all available recipes

# Default recipe displays available commands
default:
    @just --list

# === NIRI HOT-RELOAD WORKFLOWS ===

# Build Niri config and validate syntax without system rebuild
niri-validate:
    #!/usr/bin/env bash
    set -euo pipefail
    HOSTNAME=$(hostname)
    USERNAME=$(whoami)
    echo "Building home configuration for $USERNAME@$HOSTNAME..."

    # Build just the home-manager configuration
    nix build .#nixosConfigurations.$HOSTNAME.config.home-manager.users.$USERNAME.home.activationPackage \
        --out-link /tmp/niri-home-config

    # Extract and validate the Niri config
    NIRI_CONFIG="/tmp/niri-home-config/home-files/.config/niri/config.kdl"
    if [ -f "$NIRI_CONFIG" ]; then
        echo "Validating Niri config..."
        niri validate -c "$NIRI_CONFIG"
        echo "✓ Niri config is valid"
    else
        echo "✗ Error: Niri config not found at $NIRI_CONFIG"
        exit 1
    fi

# Build, validate, and hot-reload Niri config to running instance
niri-reload:
    #!/usr/bin/env bash
    set -euo pipefail

    # Validate first
    just niri-validate

    # Activate the new home-manager generation
    echo "Activating new home-manager generation..."
    /tmp/niri-home-config/activate

    # No explicit reload needed: niri watches config.kdl via inotify and
    # hot-reloads as soon as activation writes the new file above.
    echo "✓ Niri config activated (niri hot-reloads automatically)"

# Watch for Niri config changes and auto-validate
niri-watch:
    #!/usr/bin/env bash
    echo "Watching modules/home/wm/niri/ for changes..."
    echo "Press Ctrl+C to stop"
    echo ""
    while true; do
        inotifywait -q -e modify,create,delete -r modules/home/wm/niri/ && {
            echo ""
            echo "[$(date '+%H:%M:%S')] Change detected, validating..."
            just niri-validate && echo "" || echo ""
        }
    done

# Build just the Niri package from nixpkgs
niri-rebuild:
    nix build nixpkgs#niri

# === VCS HYGIENE ===

# Review local work outside main@origin. Two sections:
#   1. loose heads - offers abandoning provably redundant ones
#   2. divergent changes (same change-id, multiple visible revisions) - only
#      revisions OUTSIDE main@origin are actionable; inside main@origin they
#      are immutable merge-era duplicates (draft pinned as a GitHub merge
#      commit's second parent), summarized rather than enumerated. Actionable
#      revisions are shown per-revision; dropping is offered only when the
#      revision is absorbed by main and childless
# Anything unique or structurally pinned is display-only and needs a manual
# decision (land it as a PR or abandon it knowingly).
jj-hygiene:
    #!/usr/bin/env bash
    set -euo pipefail

    # --- section 1: loose heads ---
    mapfile -t heads < <(jj log --no-graph -r 'heads(all() ~ (::main@origin | ancestors(@)))' -T 'commit_id ++ "\n"' 2>/dev/null)
    abandoned=0
    if [ "${#heads[@]}" -eq 0 ]; then
        echo "No loose local heads outside main@origin."
    else
        echo "Loose local heads outside main@origin: ${#heads[@]}"
        echo ""
        for cid in "${heads[@]}"; do
            desc=$(jj log --no-graph -r "$cid" -T 'description.first_line()' 2>/dev/null)
            when=$(jj log --no-graph -r "$cid" -T 'committer.timestamp().format("%Y-%m-%d")' 2>/dev/null)

            differs=""
            for f in $(jj diff -r "$cid" --name-only 2>/dev/null); do
                git diff --quiet "main@origin" "$cid" -- "$f" 2>/dev/null || differs="$differs $f"
            done

            children=$(jj log --no-graph -r "$cid+" -T 'description.first_line()' 2>/dev/null | paste -sd';' -)

            echo "--- $when ${cid:0:8} ${desc:-<no description>}"
            [ -n "$children" ] && echo "    children: $children"
            if [ -n "$(jj log --no-graph -r "$cid+" -T 'commit_id' 2>/dev/null)" ]; then
                echo "    state: PINNED (has children - abandoning would rewrite them)"
            elif [ -z "$differs" ]; then
                echo "    state: ABSORBED by main (content identical)"
                read -rp "    abandon this head? [y/N] " answer
                case "$answer" in
                    y|Y)
                        jj abandon "$cid" >/dev/null
                        echo "    abandoned."
                        abandoned=$((abandoned + 1))
                        ;;
                    *)
                        echo "    kept."
                        ;;
                esac
            else
                echo "    state: UNIQUE work, differs from main:$differs"
                echo "    action: land it as a PR or abandon it deliberately:"
                echo "            jj abandon $cid"
            fi
            echo ""
        done
    fi

    # --- section 2: divergent changes ---
    # Divergence inside main@origin is immutable merge-era history: the same
    # change landed twice under one change-id (a feature-branch draft pinned as
    # the second parent of a GitHub merge commit, plus a later draft). Resolving
    # it would rewrite main and every descendant, so `jj converge` refuses by
    # design. It is summarized, never enumerated. Only divergence outside
    # main@origin is mutable and actionable.
    all_divs=$(jj log --no-graph -r 'divergent()' -T 'change_id ++ "\n"' 2>/dev/null | sort -u | wc -l)
    act_divs=$(jj log --no-graph -r 'divergent() & ~::main@origin' -T 'change_id ++ "\n"' 2>/dev/null | sort -u | wc -l)
    if [ "$all_divs" -eq 0 ]; then
        echo "No divergent changes."
    else
        echo "Divergent changes: $all_divs change-id(s), $act_divs actionable outside main@origin."
        if [ "$act_divs" -eq 0 ]; then
            echo "  All are immutable merge-era duplicates inside main@origin; nothing to resolve."
            echo "  Resolving them would rewrite main, so 'jj converge' refuses by design."
            echo ""
        else
            mapfile -t divs < <(jj log --no-graph -r 'divergent() & ~::main@origin' -T 'change_id ++ "\n"' 2>/dev/null | sort -u)
            for c in "${divs[@]}"; do
                echo "=== ${c:0:12}"
                for i in 0 1 2 3 4 5 6 7; do
                    cid=$(jj log --no-graph -r "$c/$i" -T 'commit_id' 2>/dev/null) || continue
                    [ -z "$cid" ] && continue
                    # Only off-main revisions are actionable.
                    [ -n "$(jj log --no-graph -r "ancestors(main@origin) & $cid" -T 'commit_id' 2>/dev/null)" ] && continue
                    desc=$(jj log --no-graph -r "$cid" -T 'description.first_line()' 2>/dev/null)
                    when=$(jj log --no-graph -r "$cid" -T 'committer.timestamp().format("%Y-%m-%d")' 2>/dev/null)

                    nchild=$(jj log --no-graph -r "$cid+" -T 'commit_id' 2>/dev/null | wc -l)
                    differs=""
                    for f in $(jj diff -r "$cid" --name-only 2>/dev/null); do
                        git diff --quiet "main@origin" "$cid" -- "$f" 2>/dev/null || differs="$differs $f"
                    done

                    if [ "$nchild" -gt 0 ]; then
                        echo "    /$i $when ${cid:0:8} PINNED by $nchild child commit(s): $desc"
                    elif [ -z "$differs" ]; then
                        echo "    /$i $when ${cid:0:8} redundant copy (absorbed by main)"
                        read -rp "        drop this revision? [y/N] " answer
                        case "$answer" in
                            y|Y)
                                jj abandon "$cid" >/dev/null
                                echo "        dropped."
                                abandoned=$((abandoned + 1))
                                ;;
                        esac
                    else
                        echo "    /$i $when ${cid:0:8} UNIQUE:$differs"
                        echo "        decide manually: land as PR or jj abandon $cid"
                    fi
                done
                echo ""
            done
        fi
    fi
    echo "Done. ${abandoned} revision(s) abandoned."

# === CODE QUALITY ===

# Format all Nix files
fmt:
    nix fmt

# Run all pre-commit hooks through the host's heavy slot: the hooks include
# namaka and every nix-based linter, so a concurrent validation run would
# otherwise stack evaluations on one host.
check:
    heavy prek run --all-files

# Run snapshot tests through the host's heavy slot
test:
    heavy namaka check

# Review snapshot test changes
review:
    namaka review

# Run specific VM integration test (e.g., just test-vm caddy-proxy)
test-vm NAME:
    nix build .#packages.x86_64-linux.test-{{NAME}} -L

# Run all VM integration tests (names derived from tests-vm/default.nix)
test-vm-all:
    #!/usr/bin/env bash
    set -euo pipefail
    tests=$(nix eval --raw '.#packages.x86_64-linux' \
        --apply 'ps: builtins.concatStringsSep " " (builtins.filter (n: builtins.match "test-.+" n != null) (builtins.attrNames ps))')
    for test in $tests; do
        echo "=== Running VM Test: $test ==="
        nix build ".#packages.x86_64-linux.$test" -L
    done

# Full validation: format, hooks, and tests. The heavy steps take the host's
# one heavy slot in turn (the dev shell's `heavy`); `nix fmt` stays free.
validate: fmt check test eval-packages

# Instantiate every package derivation (mirrors CI's "Evaluate package
# derivations" step). nix flake check only forces WHNF, so eval errors that
# surface solely in package contexts (e.g. VM tests importing individual
# modules) pass there and only fail CI.
eval-packages:
    heavy nix eval --json .#packages.x86_64-linux \
        --apply 'ps: builtins.mapAttrs (_: v: v.drvPath) ps' > /dev/null
    echo "All package derivations evaluated"

# === RECOVERY MEDIA ===

# Write the portable recovery ISO to a USB and refresh its UEFI entry.
# The device is erased after its model/serial/size is printed and YES is typed.
rescue-usb DEVICE:
    tools/scripts/rescue-usb.sh {{DEVICE}}

# === SYSTEM MANAGEMENT ===

# Test system configuration without making it permanent (SAFE - recommended for testing)
system-test:
    sudo nixos-rebuild test --flake .

# Build home-manager configuration without activation
home-build:
    #!/usr/bin/env bash
    HOSTNAME=$(hostname)
    USERNAME=$(whoami)
    nix build .#nixosConfigurations.$HOSTNAME.config.home-manager.users.$USERNAME.home.activationPackage \
        --out-link result-home

# Switch system specialisation temporarily (reverts on next reboot)
# Uses /nix/var/nix/profiles/system (the latest deployed generation) so that:
# - Newly rebuilt specialisations take effect without a reboot
# - headless <-> specialisation cycles work without redeploying in between
#   just activate power-saving -> just activate headless -> just activate power-saving
# Only hosts that declare hostConfig.specialisations have names to select;
# `just activate list` shows what the current host carries.
# Usage: just activate list | headless | <name>
activate NAME:
    #!/usr/bin/env bash
    set -euo pipefail
    PROFILE=/nix/var/nix/profiles/system
    MODE_FILE=/run/$(hostname)-current-mode
    HM_SERVICE="home-manager-$(whoami).service"
    USERNAME=$(whoami)

    wait_for_nix_daemon() {
        timeout 30 bash -c 'until nix-daemon --version >/dev/null 2>&1; do sleep 0.5; done' 2>/dev/null || true
    }

    graceful_niri_exit() {
        sudo -u "$USERNAME" DISPLAY= WAYLAND_DISPLAY= XDG_RUNTIME_DIR=/run/user/1000 niri msg quit 2>/dev/null || true
        timeout 5 bash -c "while systemctl --user -M ${USERNAME}@ is-active niri.service 2>/dev/null; do sleep 0.5; done" || true
    }

    case "{{NAME}}" in
        list)
            echo "headless"
            ls "$PROFILE/specialisation/" 2>/dev/null || true
            ;;
        headless)
            wait_for_nix_daemon
            if systemctl --user -M "${USERNAME}@" is-active niri.service 2>/dev/null; then
                graceful_niri_exit
            fi
            sudo "$PROFILE/bin/switch-to-configuration" test
            echo "headless" | sudo tee "$MODE_FILE" > /dev/null
            sudo systemctl restart "$HM_SERVICE"
            sudo systemctl restart getty@tty1.service
            ;;
        *)
            wait_for_nix_daemon
            if [[ ! -x "$PROFILE/specialisation/{{NAME}}/bin/switch-to-configuration" ]]; then
                echo "No specialisation '{{NAME}}' in this generation; try: just activate list" >&2
                exit 1
            fi
            sudo "$PROFILE/specialisation/{{NAME}}/bin/switch-to-configuration" test
            echo "{{NAME}}" | sudo tee "$MODE_FILE" > /dev/null
            sudo systemctl restart "$HM_SERVICE"
            ;;
    esac

# Switch to the headless mode; specialisations are named per host and selected
# with `just activate <name>`.
tty:
    just activate headless

away:
    just activate headless

desktop-status:
    @cat /run/$(hostname)-current-mode 2>/dev/null || echo "unknown"

# === QUALITY MONITORING ===

# Evaluation work counters. These are CPU-independent (thunk and function-call
# counts), so a regression is comparable across machines, unlike wall-clock
# eval time which varies with runner speed.
eval-stats HOST="m920q":
    #!/usr/bin/env bash
    set -euo pipefail
    stats="$(mktemp)"
    trap 'rm -f "$stats"' EXIT
    NIX_SHOW_STATS=1 NIX_SHOW_STATS_PATH="$stats" \
        nix eval --no-eval-cache \
        ".#nixosConfigurations.{{HOST}}.config.system.build.toplevel" \
        --apply 'x: x.drvPath' >/dev/null
    jq '{cpuTime, nrThunks, nrFunctionCalls, nrOpUpdates, nrPrimOpCalls}' "$stats"

# Profile evaluation with flamegraph visualization for identifying bottlenecks
# Output: HOST-profile.svg — open in browser or upload to https://speedscope.app
# In speedscope: use Sandwich view, filter by "derivationStrict"
profile-flamegraph HOST="desktop":
    #!/usr/bin/env bash
    set -euo pipefail
    echo "Generating flamegraph for: {{HOST}}"
    nix eval --no-eval-cache \
        ".#nixosConfigurations.{{HOST}}.config.system.build.toplevel" \
        --option eval-profiler flamegraph \
        --option eval-profile-file "{{HOST}}-profile"
    nix shell nixpkgs#flamegraph -c flamegraph.pl "{{HOST}}-profile" > "{{HOST}}-profile.svg"
    echo "Flamegraph: {{HOST}}-profile.svg"

# === FLAKE MANAGEMENT ===

# Update flake inputs
update:
    nix flake update

# Update a specific flake input
update-input INPUT:
    nix flake lock --update-input {{INPUT}}

# Bump pinned packages in pkgs/ to their latest upstream release and build them.
# Applies each package's passthru.updateScript where present (dssh,
# quantumlauncher, adguard-exporter); the rest are deliberately pinned -
# intel-lms matches Debian ABIs and the zellij plugins carry hand-ported
# patches - and are bumped by hand.
bump +ATTRS:
    #!/usr/bin/env bash
    set -euo pipefail
    for attr in {{ATTRS}}; do
      echo "==> bumping $attr"
      nix-update --flake --use-update-script --build "$attr"
    done
    nix fmt

# Check flake for errors
flake-check:
    nix flake check

# Show flake info
flake-info:
    nix flake show

# === DEPLOYMENT GUARD ===

# Run the downgrade guard against a built toplevel (default: ./result)
guard RESULT="./result":
    tools/scripts/guard-downgrades.sh {{RESULT}}

# Build the current host and check for downgrades without switching
guard-build:
    #!/usr/bin/env bash
    set -euo pipefail
    HOSTNAME=$(hostname)
    nh os build -H "$HOSTNAME" -o /tmp/nh-guard-result
    tools/scripts/guard-downgrades.sh /tmp/nh-guard-result

# Build all host closures and push them to the personal cachix
build-push-cache:
    #!/usr/bin/env bash
    set -euo pipefail
    # Fleet from the flake (the key set of nixosConfigurations).
    HOSTS="$(nix eval --raw '.#lib.deployedHosts' --apply 'hs: builtins.concatStringsSep " " hs')"
    PATHS=()
    for host in $HOSTS; do
      echo "Building $host toplevel..."
      PATHS+=("$(nix build ".#nixosConfigurations.$host.config.system.build.toplevel" --print-out-paths)")
      echo "Building $host home activation..."
      PATHS+=("$(nix build ".#nixosConfigurations.$host.config.home-manager.users.schausberger.home.activationPackage" --print-out-paths)")
    done
    echo "Building installer-iso-portable..."
    PATHS+=("$(nix build .#installer-iso-portable --print-out-paths)")
    echo "Pushing to felixschausberger.cachix.org..."
    cachix push felixschausberger "${PATHS[@]}"
