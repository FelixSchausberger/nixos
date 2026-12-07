# Emergency recovery integration for broken shell/session states.
# Exposes minimal fallback commands and systemd emergency-mode wiring.
{
  config,
  lib,
  pkgs,
  ...
}: {
  options.system.emergency = {
    enable = lib.mkEnableOption "emergency shell and recovery features";

    deadmanAutoRecover = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        When systemd lands in emergency/rescue mode, start a countdown that
        reboots the machine after a grace period. Combined with systemd-boot
        boot counting, this gives unattended self-recovery: a wedged boot is
        rolled back to the last-known-good generation instead of idling in an
        emergency shell that locks out SSH/Tailscale/network. A human reaching
        the console or SSH during the grace window can stop the countdown.
      '';
    };

    alertNtfyUrlFile = lib.mkOption {
      type = lib.types.str;
      default = config.modules.system.maintenance.monitoring.secondaryNtfyUrlFile or "";
      defaultText = lib.literalExpression ''config.modules.system.maintenance.monitoring.secondaryNtfyUrlFile or ""'';
      description = ''
        File containing the out-of-band ntfy URL alerted when emergency/rescue
        mode is reached. The local ntfy lives on the same host and is normally
        down in emergency, so the alert publishes straight to this secondary
        topic. Empty disables the alert.
      '';
    };
  };

  config = let
    isWsl = config ? wsl && (config.wsl.enable or false);
  in
    lib.mkIf config.system.emergency.enable {
      # `systemd.enableEmergencyMode` and `boot.initrd.systemd.emergencyAccess`
      # keep their upstream defaults (both true); the deadman below is the
      # only piece without an upstream primitive.

      environment.systemPackages =
        [
          (pkgs.writeShellScriptBin "emergency-mode-check" ''
            if systemctl is-system-running 2>/dev/null | grep -q emergency; then
              echo "emergency"
              exit 0
            else
              echo "normal"
              exit 1
            fi
          '')

          # One command for the emergency shell: clear the failed boot state,
          # unmount auxiliary storage without force, and bring the normal
          # targets back without letting comin redeploy the broken generation.
          # It never reboots; the deadman is stopped first so the repair cannot
          # be interrupted by the countdown.
          (pkgs.writeShellScriptBin "recover-multi-user" ''
            set -uo pipefail

            systemctl=${pkgs.systemd}/bin/systemctl
            date_cmd=${pkgs.coreutils}/bin/date
            awk_cmd=${pkgs.gawk}/bin/awk
            logfile=/run/recover-multi-user.log
            : >> "$logfile" 2>/dev/null || true

            log() {
              printf '%s\n' "recover-multi-user: $*" >&2
              printf '%s recover-multi-user: %s\n' "$("$date_cmd" -Is)" "$*" >> "$logfile" 2>/dev/null || true
              printf '%s\n' "$*" | ${pkgs.systemd}/bin/systemd-cat -t recover-multi-user 2>/dev/null || true
            }

            # A failed boot leaves the deadman counting down; it would reboot the
            # host in the middle of the repair.
            if "$systemctl" stop emergency-deadman.service 2>/dev/null; then
              log "stopped emergency-deadman"
            else
              log "emergency-deadman was not active"
            fi

            # Clear the failed state recorded by the broken boot so the targets
            # and mount units can be started again.
            "$systemctl" reset-failed 2>/dev/null || true

            # Auxiliary mounts are storage, not boot prerequisites. Stop their
            # automount units first so nothing new triggers an import, then try
            # to unmount the datasets. systemctl stop is non-forcing: a busy
            # dataset stays mounted and is reported instead of being torn out
            # from under its consumer.
            mapfile -t automounts < <("$systemctl" list-units --type=automount --all --no-legend 'per-mnt-*.automount' 2>/dev/null | "$awk_cmd" '{print $1}')
            for unit in "''${automounts[@]:-}"; do
              [ -n "$unit" ] || continue
              if "$systemctl" stop "$unit" 2>/dev/null; then
                log "stopped $unit"
              else
                log "could not stop $unit"
              fi
            done

            mapfile -t mounts < <("$systemctl" list-units --type=mount --all --no-legend 'per-mnt-*.mount' 2>/dev/null | "$awk_cmd" '{print $1}')
            if [ "''${#mounts[@]}" -gt 0 ]; then
              if "$systemctl" stop "''${mounts[@]}" 2>/dev/null; then
                log "unmounted auxiliary filesystems"
              else
                log "some auxiliary filesystems are busy; left mounted (see systemctl --failed)"
              fi
            else
              log "no auxiliary mount units to unmount"
            fi

            # Re-arm the top-level automounts so a repaired pool mounts on first
            # access.
            for unit in "''${automounts[@]:-}"; do
              [ -n "$unit" ] || continue
              if "$systemctl" start "$unit" 2>/dev/null; then
                log "re-armed $unit"
              else
                log "could not re-arm $unit"
              fi
            done

            # comin starts with multi-user and would redeploy the generation
            # that is being repaired. A runtime mask does not shadow NixOS's
            # unit file in /etc/systemd/system, so hold it with a runtime
            # drop-in conditioned on a file. The file and drop-in live in /run
            # and disappear on the next boot.
            if "$systemctl" cat comin.service >/dev/null 2>&1; then
              "$systemctl" stop comin-health.timer 2>/dev/null || true
              "$systemctl" stop comin.service 2>/dev/null || true
              ${pkgs.coreutils}/bin/touch /run/comin-hold
              ${pkgs.coreutils}/bin/mkdir -p /run/systemd/system/comin.service.d
              printf '[Unit]\nConditionPathExists=!/run/comin-hold\n' \
                > /run/systemd/system/comin.service.d/10-recover-hold.conf
              "$systemctl" daemon-reload 2>/dev/null || true
              log "held comin.service for this boot (remove /run/comin-hold to release)"
            else
              log "comin is not installed on this host"
            fi

            # Retry the failed boot targets. local-fs first: multi-user is
            # ordered after it, and a still-failing mount must be visible before
            # the services start.
            if "$systemctl" start local-fs.target; then
              log "local-fs.target reached"
            else
              log "local-fs.target still failed; inspect systemctl --failed and the mount journal"
            fi
            if "$systemctl" start multi-user.target; then
              log "multi-user.target reached"
            else
              log "multi-user.target did not reach active; inspect systemctl --failed"
            fi
            "$systemctl" start sshd.socket 2>/dev/null || true
            "$systemctl" start nix-daemon.service 2>/dev/null || true

            log "system state: $("$systemctl" is-system-running 2>/dev/null || true)"
            log "recovery log: $logfile"
            log "comin stays held until the next boot. After the repair is merged into main:"
            log "  rm -f /run/comin-hold && systemctl daemon-reload && systemctl start comin.service"
            log "no reboot was performed"
          '')
        ]
        ++ lib.optionals isWsl [
          (pkgs.writeShellScriptBin "wsl-emergency-shell" ''
            export PATH="/run/current-system/sw/bin:/usr/bin:/bin"
            echo "NixOS-WSL Emergency Recovery Shell"
            echo
            echo "Core tools: /run/current-system/sw/bin"
            echo "Recovery docs: GitHub Wiki - Emergency Recovery"
            echo
            echo "Common recovery tasks:"
            echo "  Fix fish config:    mv ~/.config/fish ~/.config/fish.backup"
            echo "  Disable auto-start: touch ~/.config/fish/EMERGENCY_MODE_ENABLED"
            echo "  Fix PATH:           export PATH=/run/current-system/sw/bin:\$PATH"
            echo "  Test rebuild:       sudo nixos-rebuild test --flake /per/etc/nixos"
            echo
            echo "From Windows: wsl.exe --exec /run/current-system/sw/bin/wsl-emergency-shell"
            exec /run/current-system/sw/bin/bash --noprofile --norc
          '')
        ];

      environment.etc."emergency-help.txt".text = let
        wslSection = lib.optionalString isWsl ''

          WSL-SPECIFIC RECOVERY

          NixOS-WSL recovery shell:
            wsl -d NixOS --system --user root -- /mnt/wslg/distro/bin/nixos-wsl-recovery

          Restart WSL:
            wsl -t NixOS    # Terminate specific distro
            wsl --shutdown  # Shutdown all distros
        '';
        wslInstructions = lib.optionalString isWsl ''

          From Windows PowerShell/CMD:
            wsl.exe --exec /run/current-system/sw/bin/bash --noprofile --norc
            wsl.exe --exec /run/current-system/sw/bin/wsl-emergency-shell
        '';
      in ''
        NixOS Emergency Recovery Guide
        ================================

        IMMEDIATE RECOVERY (Shell Lockout)
        ${wslInstructions}
        From within broken fish shell:
          exec /run/current-system/sw/bin/bash --noprofile --norc

        EMERGENCY ESCAPE HATCHES

        Disable all auto-start features:
          touch ~/.config/fish/EMERGENCY_MODE_ENABLED
          (Remove file to re-enable)

        FISH SHELL RECOVERY

        Restore fish configuration:
          mv ~/.config/fish/config.fish ~/.config/fish/config.fish.broken
          mv ~/.config/fish/config.fish.backup ~/.config/fish/config.fish

        Start fish without config:
          fish --no-config

        Reset fish to safe state:
          rm -rf ~/.config/fish
          mkdir -p ~/.config/fish
          echo "set fish_greeting" > ~/.config/fish/config.fish

        ZELLIJ RECOVERY

        SSH auto-attach to Zellij is disabled while emergency mode is active
        (see "SYSTEM EMERGENCY MODE" below).

        Fix Zellij configuration:
          mv ~/.config/zellij/config.kdl ~/.config/zellij/config.kdl.backup
          zellij setup --generate-config

        SYSTEM EMERGENCY MODE

        Enter/exit systemd emergency mode:
          systemctl emergency         # Enter emergency mode
          systemctl default           # Exit emergency mode
          systemctl is-system-running # Check current mode
          journalctl --grep=emergency # View emergency logs

        BOOT RECOVERY

        Kernel parameters for recovery:
          systemd.unit=rescue.target    # Rescue mode
          systemd.unit=emergency.target # Emergency mode
          init=/bin/bash                # Minimal shell (last resort)

        PATH NOT SET

        Export PATH manually:
          export PATH="/run/current-system/sw/bin:/usr/bin:/bin"

        NIXOS REBUILD

        Test configuration safely:
          sudo nixos-rebuild test --flake /per/etc/nixos

        Apply configuration:
          sudo nixos-rebuild switch --flake /per/etc/nixos

        Rollback to previous generation:
          sudo nixos-rebuild --rollback switch${wslSection}
      '';

      boot.initrd.systemd.settings.Manager = {
        DefaultStandardOutput = "tty";
        DefaultStandardError = "tty";
      };

      systemd = {
        # Emergency/rescue are exactly when the normal remote paths are gone:
        # sockets.target and multi-user.target are not reached, so neither the
        # sshd socket nor the daemon starts on its own. Add the OpenSSH entry
        # point to both targets so a failed boot stays reachable over the LAN or
        # tailnet instead of requiring AMT/console access.
        # The default dependencies include Requires=sysinit.target, which a
        # local-fs failure never reaches, so the units would be ordered but
        # unstartable in exactly the boot they exist for.
        sockets.sshd = lib.mkIf (config.services.openssh.enable && config.services.openssh.startWhenNeeded) {
          wantedBy = lib.mkForce ["sockets.target" "emergency.target" "rescue.target"];
          unitConfig.DefaultDependencies = "no";
          before = ["shutdown.target"];
          conflicts = ["shutdown.target"];
        };
        services.sshd = lib.mkIf (config.services.openssh.enable && !config.services.openssh.startWhenNeeded) {
          wantedBy = lib.mkForce ["multi-user.target" "emergency.target" "rescue.target"];
          unitConfig.DefaultDependencies = "no";
          before = ["shutdown.target"];
          conflicts = ["shutdown.target"];
        };
        services.sshd-keygen = lib.mkIf config.services.openssh.enable {
          unitConfig = {
            DefaultDependencies = "no";
            RequiresMountsFor = "/etc/ssh";
          };
          before = ["shutdown.target"];
          conflicts = ["shutdown.target"];
        };

        # A listening socket is useless without an address: networkd is wanted
        # by multi-user.target only, so a fresh emergency boot otherwise leaves
        # eno1 unconfigured and the SSH listener unreachable. The headless hosts
        # use networkd; a NetworkManager host still needs
        # `systemctl start NetworkManager` from the console.
        services.systemd-networkd = lib.mkIf config.networking.useNetworkd {
          wantedBy = ["emergency.target" "rescue.target"];
        };

        # Publish the emergency state out of band. The normal alert path runs on
        # this host's ntfy and monitoring services, neither of which starts in
        # emergency; this oneshot uses the secret-backed secondary topic
        # directly. It returns success when the channel is missing so a broken
        # notification cannot hold the emergency target open.
        services.emergency-alert = lib.mkIf (config.system.emergency.alertNtfyUrlFile != "") {
          description = "Send an out-of-band alert when emergency/rescue mode is reached";
          wantedBy = ["emergency.target" "rescue.target"];
          # The publish needs the address networkd is configuring; wait for the
          # online target, but keep it a Wants so a network failure still lets
          # the alert run and fail into the journal.
          wants = ["network-online.target"];
          after = ["emergency.target" "rescue.target" "network-online.target"];
          before = ["shutdown.target"];
          conflicts = ["shutdown.target"];
          unitConfig = {
            DefaultDependencies = "no";
            RequiresMountsFor = "/run";
          };
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
          };
          path = [pkgs.coreutils pkgs.curl pkgs.gawk pkgs.iproute2 pkgs.systemd];
          script = ''
            set -u
            ${(import ../../lib/ntfy-send.nix {inherit pkgs lib;}) {
              secondaryFile = config.system.emergency.alertNtfyUrlFile;
            }}
            state=$(systemctl is-system-running 2>/dev/null || true)
            failed=$(systemctl --failed --no-legend --no-pager 2>/dev/null | head -20 || true)
            host=$(uname -n)
            # The alert is read off-host, and MagicDNS is down with Tailscale in
            # emergency. Report the LAN address networkd just configured; the
            # message is shared by every host, so it cannot hardcode one.
            address=$(ip -4 -o addr show scope global 2>/dev/null | awk '{print $4}' | cut -d/ -f1 | head -n1 || true)
            body="$host reached $state at $(date -Is). Failed units: ''${failed:-none}. Recovery: ssh schausberger@''${address:-$host} (sshd is enabled in emergency/rescue); console on ttyS0/AMT SOL."
            ntfy_send "Emergency mode on $host" "urgent" "warning,rotating_light" "$body"
          '';
        };
      };

      # Deadman switch: only active in emergency/rescue mode. Starts a long
      # countdown; if no human stops it before it elapses, the machine reboots
      # so systemd-boot boot counting rolls back to the previous generation.
      # A human at the console can cancel it (systemctl stop emergency-deadman).
      systemd.services.emergency-deadman = lib.mkIf config.system.emergency.deadmanAutoRecover {
        description = "Reboot after grace period in emergency/rescue mode";
        wantedBy = ["emergency.target" "rescue.target"];
        after = ["emergency.target" "rescue.target"];
        before = ["shutdown.target"];
        conflicts = ["shutdown.target"];
        unitConfig = {
          DefaultDependencies = "no";
          RequiresMountsFor = "/run";
        };
        # A long-running process, not a oneshot: a oneshot would stay
        # "activating" for the whole grace period, and a stop issued while its
        # start job is queued is rejected as a transaction conflict.
        serviceConfig = {
          Type = "simple";
          ExecStart = "${pkgs.writeShellScript "emergency-deadman" ''
            echo "Emergency/rescue mode reached. Reboot in 1200s unless cancelled (systemctl stop emergency-deadman)." >&2
            sleep 1200
            echo "Deadman expired; rebooting to trigger boot-counting rollback." >&2
            ${pkgs.systemd}/bin/systemctl reboot
          ''}";
        };
      };
    };
}
