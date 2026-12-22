# FelixSchausberger/nixos

[![CI Pipeline](https://github.com/FelixSchausberger/nixos/actions/workflows/ci.yml/badge.svg)](https://github.com/FelixSchausberger/nixos/actions)
[![Cachix Cache](https://github.com/FelixSchausberger/nixos/actions/workflows/cachix-push.yml/badge.svg)](https://github.com/FelixSchausberger/nixos/actions/workflows/cachix-push.yml)
[![Daily Dependency Updates](https://github.com/FelixSchausberger/nixos/actions/workflows/daily-updates.yml/badge.svg)](https://github.com/FelixSchausberger/nixos/actions/workflows/daily-updates.yml)

## About

NixOS and Home Manager configuration using flakes and flake-parts architecture.
Supports multiple hosts with modular system and home configurations, ZFS with
opt-in state, and sops-nix secret management.

## Architecture

### Directory Structure

```text
.
├── flake.nix              # Main flake configuration with inputs and outputs
├── flake-parts/           # Per-system outputs (packages, apps, dev shell, checks)
├── hosts/                 # System-level configurations per machine
│   ├── desktop/           # deployed
│   ├── hp-probook-wsl/    # deployed
│   ├── m920q/             # deployed
│   ├── portable/          # portable recovery ISO (.#installer-iso-portable)
│   ├── surface/           # full configuration, built by CI
│   └── hp-probook-vmware/ # shelf config (flake.legacyConfigurations)
├── home/profiles/         # User-specific configurations per machine
├── modules/               # Reusable system and home manager modules
│   ├── system/            # System modules (core, hardware, networking)
│   └── home/              # Home manager modules
├── apps/                  # Flake apps (install-remote, nixos-anywhere, keys)
├── droid/                 # nix-on-droid phone environment
├── pkgs/                  # Custom package definitions
├── tools/                 # Utility scripts, templates, and builders
├── lib/                   # Custom utility functions and shared data
├── secrets/               # Encrypted secrets managed by sops-nix
├── tests/                 # Snapshot tests using namaka
└── tests-vm/              # NixOS VM integration tests (packages.test-<name>)
```

### Module System

System modules in `modules/system/`:

- containers: Container configuration
- development: Development tools and environment
- emergency-shell: Emergency shell system integration
- fonts: System fonts configuration
- hardware: Hardware-specific configurations
- home-manager: Home Manager integration
- maintenance: System maintenance configuration
- wm: Window manager system integration

Home modules in `modules/home/`:

- gui: Desktop applications (browsers, terminals, COSMIC)
- tui: Terminal applications (editors, file managers, git, nh)
- shells: Shell configurations (bash, fish) and shell integrations
  (starship, direnv, fzf, zoxide, eza, bat)
- themes: Theme system with TUI/GUI separation
- wallpapers: Wallpaper configurations
- wm: Window manager configurations (COSMIC, Niri)
- profiles: Per-host profile fragments and specialisations

Wallpapers are runtime data: the pool root holds one directory per type
(`landscapes/`, `plants/`, `space/`, ...). Where awww owns the wallpaper, a
user timer picks a random image from the pool every 30 minutes and applies it,
including the blurred overview backdrop; hosts that do not mount the pool
rotate the bundled set in `modules/home/wallpapers/`. Noctalia and DMS render
their own wallpaper. The timer publishes `current.jpg` in the pool root, so the
homepage dashboard, the media kiosk and COSMIC follow the same image. If the
pool is unmounted, the seeded copy stays and the consumers fall back to the
packaged default. `wallpaper-next` forces a rotation now and `wallpaper-list`
lists the pool.

The build-time color scheme is separate: `modules.system.stylix-catppuccin.scheme`
selects `catppuccin-mocha`, `everforest-dark` or `ascii-mono` for Stylix, the
shell theme targets and the custom stack. Switching it regenerates app configs
and needs a rebuild.

### Package Exports

`flake-parts/packages.nix` is the registry. It re-exports a few nixpkgs
packages the shells use (for example `lumen`) and builds the fleet's own
tools: `jj-tools` (`jjwork`, `jjpush`, `jjtest`, `jj-tidy`), `pixel-provision`,
the Zellij plugins, and the three installer ISOs
(`installer-iso-minimal`, `installer-iso-full`, `installer-iso-portable`).

### Host Configuration

Each host defines:

- Hardware configuration (`hardware-configuration.nix`)
- Boot configuration (`boot-zfs.nix`)
- System configuration (`default.nix`)
- Home Manager profile in `home/profiles/hostname/`

## Development Workflow

### Jujutsu Workflow (Recommended)

```bash
# Start a session (fetch, rebase onto main, detect conflicts)
jjwork

# Make changes (jj automatically tracks them)
# Edit files...

# Update commit description with AI assistance
jjdescribe

# Push and create PR with auto-merge
jjpush
# → Uses the workmux seat bookmark or creates one from the commit description
# → Pushes changes
# → Creates PR with auto-merge label
# → CI runs automatically
# → Auto-merges when all checks pass ✅
```

### Parallel Agent Workflow (workmux)

Agents run in workmux seats (jj workspaces under
`~/.local/share/wmseat/<project>/<handle>`). The human opens the primary
OpenCode TUI and starts a fresh orchestrator with `+ New session`; orchestrator
sessions belong in the primary (`+` in a worker window is not a way to start an
orchestrator), and `/sessions` titles carry `o:` for orchestrators and `w:`
for workers. The first prompt is admitted only after the server workflow plugin
verifies the primary checkout is a clean jj working copy and refreshes it onto
`main@origin`. The orchestrator is read-only
in `/per/etc/nixos`, writes briefs under
`~/.local/state/opencode/orchestrator/`, and creates a seat with
`workmux spawn <task> --base main@origin --prompt-file <brief>`. The wrapper
provisions a headless jj workspace and handle bookmark with the patched workmux
`add --headless --json`, creates the worker session on the shared OpenCode
server (`agent: worker`, `title` set to the handle, `metadata.workmux`
owner/handle), and queues the brief; no Rex window or shell split opens at
spawn. The `post_create` hook moves the bookmark onto the seat working copy so
`jjpush` publishes the handle as the PR head. `jj-tidy` keeps active workmux
seat bookmarks, and `jjpush` restores a missing handle bookmark and records the
pushed PR head in existing workmux worktree metadata
(`workmux.worktree.<handle>.pr-head`). The declarative hooks run with managed
`setup.json`, `nerdfont: true`, `auto_update_check: false` and the patched
`workmux-status` plugin outside `plugins/`. The `workmux` wrapper resolves a
missing `REX_BLOCK` from the live `rex-seat` claim for the session and defaults
`REX_SERVER`; without a claim it refuses rather than falling back to tmux. It
also carries the invoking orchestrator session id into pane-backed worker
panes, and the patched workmux status transition queues one completion prompt
to that orchestrator session through the shared server prompt API when a
pane-backed worker reaches done; background workers have no pane or status row
and report through their queued report prompt instead. Plain
`workmux send <handle> <message>` queues on a matching background worker
session and otherwise passes through to the patched workmux; `workmux wait`
applies to pane-backed agents only.
When a plan is ready, the orchestrator audits it with the read-only
`design-auditor` subagent (inline `design-audit` fallback), writes
`~/.local/state/opencode/orchestrator/<session-id>/plan.md` and announces it;
`ctrl+alt+p` opens `plan.md` (other `.md` files in that directory appear in a
picker with `plan.md` first/default) and queues the decision to the same
OpenCode session.

The worker runs `jjwork` once in its worktree, implements the brief, validates
with `nix fmt` and the heavy checks through the host's single slot, runs
`/review` to write `REVIEW.md`, writes its report and stops before push. It
queues one concise prompt to the orchestrator session id from the brief
(`opencode api post /api/session/<orchestrator-id>/prompt` with
`delivery: "queue"`) when the report is ready, when blocked (`needs you`) and
after landing with the merged PR URL; no polling or repeated messages. A
pane-backed seat's done transition also wakes the owning orchestrator through
the workmux completion prompt; background workers have no pane or status row,
so their queued report prompt is the handoff. The human monitors with `workmux
sidebar`, `workmux dashboard` and `workmux status` (machine state: `workmux
list --json`, `workmux status --json`); the sidebar orchestrator tile carries
`{workers}`, the live count of active worker sessions owned by that
orchestrator through `metadata.workmux.owner`. In Rex, `ctrl+alt+w` toggles the
workmux dashboard in a floating layer over the focused pane's working
directory, closing the layer when the dashboard quits. The dashboard Worktrees
view lists seats and Enter opens a worker window on demand (the agent pane plus
shell split); the status plugin disables its hooks for that opened background worker
view so it adds no agent row. The queued report prompt wakes the orchestrator,
which reads the report and `REVIEW.md`, posts the review summary and waits for
the human's decision. The human reviews the diff in an opened worker window's
shell pane with tuicr or the dashboard diff, and conveys the decision in chat.
On approval the orchestrator relays
`workmux send <handle> "the human approved; land it"`; the worker runs
`heavy prek run --all-files`, `jjpush` (PR + auto-merge) and watches
`gh pr checks`. After verifying the merge with `gh pr view`/`gh pr checks`, the
orchestrator runs `workmux remove <handle> --keep-branch` and `jj-tidy`; the
fail-closed `pre_remove` hook queries the handle, the PR head recorded in
workmux worktree metadata, and local bookmarks on the worktree working-copy
commit `@`, requires every PR found to be `MERGED`, and the W1
`post_quarantine` hook moves worktree trash into the RIP graveyard.
Scratch or manual seats use `WMSEAT_ALLOW_REMOVE=1 workmux remove <handle>`
only on an empty PR list; `workmux merge` stays disabled. `rex-seat` is the
generic pane-claim bridge for the workmux wrapper. Full lifecycle and safety
rules are in the `workmux-seats` skill.

### Clean History Practices

`main` is linear from the squash-merge boundary onward: every PR lands as a
single commit, so one PR must carry exactly one concern.

- **One concern per change and per PR.** A squash-merged PR collapses to one
  commit; bundling unrelated changes produces one unrelated commit.
- **Split before pushing.** `jj split` breaks a mixed working copy into
  per-concern changes; `jj absorb` folds follow-up fixes into the commit they
  belong to; `jj parallelize` turns accidentally-stacked independent changes
  into siblings.
- **Rebase only with jj.** In this colocated repo `git rebase`,
  `git commit --amend`, and `gh stack` rebase/sync verbs run a second rebase
  engine and produce divergent change-ids. Use `jj rebase -d main@origin`.
- **Iterate with the testing branch.** No background job rewrites the clone.
  `jjtest` points `testing-<hostname>` at a change for the local comin remote,
  which applies it with `switch-to-configuration test` (no bootloader change);
  `jjpush` lands the change on `main` through a PR.
- **Describe every change.** `jjpush` refuses undescribed commits between
  `main@origin` and `@`.

### Divergent Change-ids

`jj log` warns about divergent changes. Divergence outside `main@origin` is
actionable: resolve it with `jj converge` (or `jj abandon` /
`jj metaedit --update-change-id` on the redundant revision), and `jjwork`
reports it. Divergence *inside* `main@origin` is immutable: it records the
pre-squash merge-commit era (2026-04 through 2026-08-24) where the same change
landed twice under one change-id. `jj converge` refuses to rewrite it by design;
leave it alone. To see only the actionable set:

```bash
jj log -r 'divergent() & ~::main@origin'
```

### Git Interoperability

Git is present because the repository is colocated and some tooling expects
it, but the workflow is jj-only. Agents are denied `git commit`, `git rebase`,
`git stash` and `git push`; bookmarks are created by `jjpush` from the workmux
seat handle or the change description. Do not push a named branch by hand.

## Conventions

### Commit Messages

Follow Conventional Commits specification:

- `feat:` - New feature
- `fix:` - Bug fix
- `chore:` - Maintenance tasks
- `docs:` - Documentation changes
- `refactor:` - Code restructuring without behavior changes
- `test:` - Test additions or modifications
- `ci:` - CI/CD configuration changes

Examples:

```text
feat: add ZFS encryption support
fix: resolve fish shell startup loop
chore: update flake inputs
docs: improve emergency recovery guide
```

## Build and Deploy

### Local Build Commands

```bash
# System rebuild
sudo nixos-rebuild switch --flake .#hostname
sudo nixos-rebuild test --flake .                # Temporary, no bootloader changes

# Using nh (recommended)
nh os switch                                     # Build and activate (includes Home Manager)
nh os test                                       # Temporary testing
nh os build                                      # Build without activating

# Aliases available in shell
deploy                                           # Build committed config, guard, then switch
update                                           # Trigger CI lock refresh, wait for merge, converge comin
clean                                            # Clean old generations
```

### Update Flow and Downgrade Guard

`flake.lock` has a single writer: the `daily-updates.yml` GitHub Actions
workflow (daily cron at 05:00 UTC, also dispatchable on demand; GitHub
typically starts the scheduled run several hours later). The lock PR is
created with the fine-grained `LOCKS_UPDATE_PAT` secret (repo-scoped,
Contents and Pull requests read/write); a PR created with the default
`GITHUB_TOKEN` would not trigger CI or auto-merge workflows at all. After a
lock PR merges, `cachix-push.yml` builds every host toplevel and warms the
cachix cache; hosts then converge automatically through
[comin](https://github.com/nlewo/comin), which polls main every 60 seconds
and deploys `nixosConfigurations.<hostname>`.

- `update` runs `tools/scripts/update-system.sh`: it dispatches the workflow,
  blocks until the PR auto-merges (handles "nothing new" gracefully), syncs
  the working copy onto main via `jjwork`, and triggers a comin fetch for
  immediate convergence (a restart remains as fallback if the daemon is
  wedged). Timeout is `UPDATE_TIMEOUT_SECS` (default 1200); a timeout is
  non-fatal because automation converges later.
- `neovim-nightly-overlay` is the one pinned input: the daily run refreshes
  every other input and deliberately skips it (flake.nix). Bump it manually
  with `nix flake update neovim-nightly-overlay` when a new master snapshot
  is wanted; the bump's closure is built once on the runner and then served
  to every host from the personal cache.
- `deploy` builds the committed config locally and switches after the guard.
- `jjtest [rev]` moves the per-host `testing-<hostname>` bookmark to `rev`
  (default `@`) for the comin local remote on the development host. comin
  applies it with `switch-to-configuration test` within one poll - no
  bootloader change - so WIP can be evaluated without landing it on `main`.

Deploys are protected by `tools/scripts/guard-downgrades.sh`, which compares
the currently active system against the freshly built toplevel and blocks the
deployment if any package would be downgraded. The automated comin path
cannot block - a blocked host would go stale while unattended - so
`detect-downgrades.sh` runs after each automated deployment and reports any
version regressions to ntfy; a bad lock is healed by reverting its commit on
main, after which every host converges back within one poll period.

Override to allow downgrades deliberately (for pinned versions):

```bash
deploy-allow pkg1 pkg2                                       # Allow specific packages (fish)
ALLOW_DOWNGRADES="pkg1 pkg2" deploy                          # Same, any shell
just guard-build                                             # Check current host without switching
```

There is intentionally no allow-everything bypass: every exception names its
packages so regressions stay auditable. `deploy-allow` with no package names
is identical to `deploy`.

### Quick VM Installation with nixos-anywhere (Recommended)

For VMware/VirtualBox VMs, use nixos-anywhere instead of building a custom ISO.

#### Automated Installation (Fully Automated - Recommended)

**Using custom ISO with SSH keys pre-configured:**

1. **Build custom minimal ISO** (one-time, or when SSH keys change)

   ```bash
   nix build .#installer-iso-minimal
   # ISO will be in ./result/iso/nixos-installer-minimal.iso
   ```

2. **Boot VM with custom ISO**
   - Attach the custom ISO to your VM
   - Boot the VM
   - Get IP address: `ip addr show`
   - **No password setup needed** - SSH keys already configured!

3. **Install from your dev machine** (fully automated)

   ```bash
   nix run .#install-remote desktop <vm-ip-address>
   ```

This automatically:

- Connects via SSH using your pre-configured keys (no password needed)
- Copies SSH keys from executing host to target for sops decryption and GitHub auth
- Installs NixOS with disko configuration
- Clones repository to `/per/etc/nixos` on target
- Validates installation succeeds

**Prerequisites:**

- Custom ISO built with `nix build .#installer-iso-minimal`
- SSH key at `~/.ssh/id_ed25519` on the host executing the command
- VM booted with custom ISO
- Bitwarden CLI pointed at the fleet Vaultwarden once:
  `nix shell nixpkgs#bitwarden-cli -c bw config server https://m920q.tailf2f0ca.ts.net:8447`
  (the CLI otherwise silently targets bitwarden.com, where unlocking fails
  with a misleading "invalid master password")

**What's pre-configured in the custom ISO:**

- Your SSH public key in `/root/.ssh/authorized_keys`
- SSH server enabled and ready
- All installation tools pre-installed
- Configuration repo available at `/per/etc/nixos`

**Troubleshooting:**

- If SSH fails: Verify custom ISO was built with latest config
  containing your SSH key
- If SSH key missing: Ensure `~/.ssh/id_ed25519` exists on your dev machine
- If repo clone fails: Manually clone with
  `ssh root@<vm-ip> "git clone https://github.com/FelixSchausberger/nixos.git /per/etc/nixos"`

#### Bare Metal Without ISO (Existing NixOS Install)

When the target already runs NixOS but has no usable SSH (old install with
`services.openssh` disabled, fleet firewall not yet opening port 22),
nixos-anywhere's kexec path still works after a one-time unlock on the
target's console:

1. **Open the firewall** (old fleet images shipped `allowPing` only):

   ```bash
   sudo systemctl stop firewall
   ```

2. **Start a temporary sshd** from a nix shell (works even when
   `services.openssh` was never enabled: the privsep user and host keys are
   created on the fly; everything vanishes with the fresh install). The
   pubkey is fetched from the repo instead of being pasted, so the terminal
   cannot mangle it:

   ```bash
   sudo nix --extra-experimental-features 'nix-command flakes' shell nixpkgs#openssh -c bash -c '
   pkill -x sshd; sleep 1
   install -d -m700 /root/.ssh
   curl -fsSL https://raw.githubusercontent.com/FelixSchausberger/nixos/main/hosts/installer/authorized_keys > /root/.ssh/authorized_keys
   chmod 600 /root/.ssh/authorized_keys
   [ -f /tmp/tmphostkey ] || ssh-keygen -t ed25519 -N "" -f /tmp/tmphostkey -q
   SSHD_BIN=$(command -v sshd)
   nohup "$SSHD_BIN" -D -e -f /dev/null \
     -o HostKey=/tmp/tmphostkey \
     -o PermitRootLogin=prohibit-password \
     -o PubkeyAuthentication=yes \
     -o AuthorizedKeysFile=/root/.ssh/authorized_keys \
     -o StrictModes=no \
     -o PasswordAuthentication=no \
     >/tmp/tmpsshd.log 2>&1 &
   sleep 1
   ss -tln | grep -q ":22 " && echo TMP_SSHD_UP || { echo FAILED; tail -10 /tmp/tmpsshd.log; }
   '
   ```

   nixpkgs' sshd re-execs itself, so the binary must be started with an
   absolute path (`"$SSHD_BIN"`, never bare `sshd`), and nixpkgs' build
   expects `/etc/ssh/sshd_config` to exist — passing `-f /dev/null` with
   explicit `-o` flags avoids both traps.

3. **Install from your dev machine** (same as the VM flow; nixos-anywhere
   kexecs the target into the installer and the temp sshd disappears with
   the old system):

   ```bash
   nix run .#install-remote surface <target-ip>
   ```

#### Alternative: Standard ISO with Manual Setup

If you prefer using a standard NixOS ISO:

1. **Download standard NixOS minimal ISO**

   ```bash
   # From nixos.org/download
   ```

2. **Boot VM and set up SSH access**

   ```bash
   # On the VM:
   passwd  # Set root password
   ip addr show  # Get IP address

   # From dev machine:
   ssh-copy-id root@<vm-ip>  # Copy SSH keys (one-time)
   ```

3. **Install from your dev machine**

   ```bash
   nix run .#install-remote desktop <vm-ip-address>
   ```

#### Manual Installation

For manual control or custom configurations:

1. **Download standard NixOS minimal ISO** (same as above)

2. **Boot VM with standard ISO** (same as above)

3. **Install from your dev machine**

   ```bash
   nix run github:nix-community/nixos-anywhere -- \
     --flake .#desktop \
     root@<vm-ip-address>
   ```

   **Note**: The disk device (`/dev/sda`) is configured in the disko
   configuration file. If your VM uses a different disk device (like
   `/dev/nvme0n1`), update it in `hosts/desktop/disko.nix`.

4. **Post-installation setup** (manual only)

   ```bash
   # Copy SSH keys (used by sops for secret decryption)
   scp ~/.ssh/id_ed25519 root@<vm-ip>:/per/home/schausberger/.ssh/id_ed25519
   scp ~/.ssh/id_ed25519.pub root@<vm-ip>:/per/home/schausberger/.ssh/id_ed25519.pub

   # Clone repository
   ssh root@<vm-ip> "git clone <https://github.com/FelixSchausberger/nixos.git> /per/etc/nixos"
   ```

**Requirements:**

- VM must have network access
- SSH must be reachable from dev machine
- Disko configuration must exist for the host (already configured for all hosts)

See [nixos-anywhere documentation](https://nix-community.github.io/nixos-anywhere/) for advanced options.

### Custom Installer ISO (ZFS-ready)

**Note**: For simple VM installations, consider using
[nixos-anywhere](#quick-vm-installation-with-nixos-anywhere-recommended)
instead. Custom ISOs are best for:

- Physical hardware without network access
- Recovery scenarios
- Air-gapped installations

This repo can build a self-contained installer ISO that includes the repo
checkout, ZFS tooling, and the interactive `install-nixos.sh` helper.

Two ISO variants are available:

- **Minimal ISO** (~1.5GB): Fast rebuilds for testing - `nix build .#installer-iso-minimal`
- **Full ISO** (~4.2GB): Complete recovery environment - `nix build .#installer-iso-full`

1. **Add SSH keys for remote installs (optional)**

   ```bash
   # Create authorized_keys file (gitignored)
   cat ~/.ssh/id_ed25519.pub > hosts/installer/authorized_keys
   ```

   Multiple keys can be appended with `cat >> hosts/installer/authorized_keys`.

2. **Build the ISO**

   ```bash
   nix build .#installer-iso-minimal  # Or .#installer-iso-full
   ```

   The artifact appears in `result/iso/` (filename includes nixpkgs version).

3. **Write to USB drive**

   ```bash
   sudo dd if=result/iso/*.iso of=/dev/sdX bs=4M status=progress conv=fsync
   ```

   Replace `/dev/sdX` with your USB device.

4. **Boot and install**
   - The live system includes the repo at `/per/etc/nixos`
   - SSH is available if you configured keys in step 1
   - Run `/per/etc/nixos/tools/scripts/install-nixos.sh` for guided installation
     (supports `desktop`, `surface`, and `m920q`; WSL and shelf configs are
     excluded)

See `hosts/installer/README.md` for complete installation documentation.

#### Troubleshooting VM Installation

**FlakeHub Resolution Errors:**
If you see errors like `path 'https://api.flakehub.com/...' does not exist`:

- This occurs when building from inside the installer ISO
- Solution: Use [nixos-anywhere](#quick-vm-installation-with-nixos-anywhere-recommended)
  from your dev machine instead
- Alternative: Follow the manual symlink workaround in the installer welcome message

**Why does deploy work locally but fail in VMs?**

- Local systems have full network stack and FlakeHub access
- Installer ISOs have limited network during early evaluation
- nixos-anywhere solves this by building on the dev machine

**Network Access:**
Ensure the VM can reach your dev machine:

```bash
# From VM: Test connectivity
ping <dev-machine-ip>

# From dev machine: Test SSH
ssh root@<vm-ip>
```

### Testing

```bash
# Flake validation
nix flake check

# Snapshot tests (namaka)
namaka check                                     # Run all tests
namaka review                                    # Review and update snapshots

# Pre-commit hooks (prek). jj has no index, so always pass --all-files.
prek run --all-files                            # Run all hooks

# Flake input health (flake-checker)
flake-checker                                    # Check flake.lock health
flake-checker --no-telemetry                     # Disable telemetry
flake-checker --check-outdated --check-owner     # Specific checks only

# VM integration tests: every tests-vm/default.nix entry is packages.test-<name>
just test-vm caddy-proxy
just test-vm-all
```

### CI/CD Pipeline

#### Build CI

CI handles heavy build operations:

- NixOS system configurations for all hosts
- Custom package builds
- Namaka snapshot tests
- Multi-architecture support ready

#### GitHub Actions (Validation & Security)

GitHub Actions handles quick validation and security scanning:

- Security scans (Trivy, TruffleHog)
- Pre-commit hooks validation
- Fish shell syntax validation
- Flake metadata validation
- Flake input health checks (advisory)
- Automated dependency updates
- Auto-merge for PRs with `auto-merge` label

Configuration: `.github/workflows/ci.yml`, `.github/workflows/auto-merge.yml`

#### Binary Caches

- **Primary**: cache.nixos.org (official NixOS cache)
- **Personal**: felixschausberger.cachix.org (custom builds)
- **Community**: nix-community.cachix.org and project-specific caches

All caches configured in `modules/system/nix.nix` with priority-based
fallback.

The personal cache is populated automatically: the `cachix-push.yml` workflow
builds every host configuration (system toplevel + home activation) on push to
main and pushes the closures to `felixschausberger.cachix.org`. Hosts then
substitute these prebuilt closures instead of rebuilding them, so deployments
only download and activate.

Requires the `CACHIX_AUTH_TOKEN` GitHub secret (add once):
`cachix authtoken`, then add the token to repository secrets.

To populate manually from any machine:

```bash
just build-push-cache
```

## Additional Documentation

Detailed guides available in the [Wiki](../../wiki):

- **[Installation Guide](../../wiki/Installation)** - Disko automated
  installation, ZFS setup, post-installation configuration
- **[Secret Management](../../wiki/Secret-Management)** - Detailed sops-nix usage and key management
- **[Emergency Recovery](../../wiki/Emergency-Recovery)** - Complete recovery procedures and troubleshooting

### Quick Reference

Installation quick start:

```bash
git clone git@github.com:FelixSchausberger/nixos.git
cd nixos
# See wiki Installation.md for detailed setup
```

Secret management:

```bash
sops edit secrets/secrets.yaml                   # Edit secrets
```

Emergency recovery:

```bash
emergency-status                                 # Check emergency status
emergency-help                                   # Display emergency guide
sudo systemctl emergency                         # Enter emergency mode
```

WSL-specific recovery (from Windows):

```powershell
wsl --exec /run/current-system/sw/bin/wsl-emergency-shell
wsl --exec /run/current-system/sw/bin/bash --noprofile --norc
```

See wiki for complete documentation.
