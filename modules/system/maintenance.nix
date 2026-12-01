# Scheduled maintenance orchestration for health checks, cleanup, and alerting.
# Centralizes recurring host hygiene tasks under one opt-in module.
# Lock updates are intentionally not automated per host: they flow through
# the reviewed daily-updates CI PR, and comin converges hosts to main; the
# optional lock-refresh watchdog observes that CI from a trusted host.
{
  config,
  lib,
  pkgs,
  ...
}: let
  # Panic-evidence helper for the unclean-shutdown alert. systemd-pstore moves
  # each panic record out of the pstore backend at boot (on hosts with a
  # ramoops region such as the m920q host config, into
  # /var/lib/systemd/pstore), and this helper hands the newest record's tail
  # to the unclean-shutdown ntfy message so the death alert itself carries
  # the kernel trace. A dmesg record holds the dmesg ring tail starting with
  # a "Panic#<n> Part<m>" line and ending at the panic itself; a compressed
  # variant embeds a deflate stream and is detected by the content failing
  # UTF-8 decoding. Records archive with COPY_REPLACE, so a later death of
  # the same zone replaces the older archive and the highest zone id is a
  # real, current record in the one-death-per-boot case a single alert
  # judges. The full record is copied to
  # /var/lib/crash-detect/last-panic-dmesg for long-form forensics beyond
  # what the alert carries. An empty archive exits silently; the caller then
  # leaves its alert message unchanged.
  panicEvidenceTail = pkgs.writeShellApplication {
    name = "panic-evidence-tail";
    runtimeInputs = [pkgs.coreutils pkgs.findutils pkgs.python3];
    text = ''
            archive_dir=/var/lib/systemd/pstore
            full_copy=/var/lib/crash-detect/last-panic-dmesg

            name=$(find "$archive_dir" -maxdepth 1 -name 'dmesg-ramoops-*' -printf '%f\n' 2>/dev/null | sort -V | tail -1) || true
            if [[ -z "$name" ]]; then
              exit 0
            fi
            src="$archive_dir/$name"
            mkdir -p "$(dirname "$full_copy")"
            cp -f -- "$src" "$full_copy"
            python3 -c '
      import sys, zlib

      data = open(sys.argv[1], "rb").read()
      try:
          data.decode("utf-8")
          decoded = data
      except UnicodeDecodeError:
          # Not text: a deflate stream. The kernel crypto comp emits the zlib
          # format; try the raw variant too, once on the whole data and once
          # after a leading text line, since the record comment may sit
          # inside or outside the stream.
          decoded = None
          for stream in (data, data[data.find(b"\n") + 1 :]):
              if not stream or decoded is not None:
                  continue
              for wbits in (15, -15):
                  try:
                      decoded = zlib.decompress(stream, wbits)
                      break
                  except zlib.error:
                      pass
              if decoded is not None:
                  break
          if decoded is None:
              sys.stderr.write(
                  "panic-evidence-tail: record is neither text nor deflate: %s\n" % sys.argv[1]
              )
              sys.exit(0)
      lines = decoded.decode("utf-8", "replace").splitlines()
      print("\n".join(lines[-40:])[-1600:])
      ' "$src"
    '';
  };
in {
  options.modules.system.maintenance = {
    enable = lib.mkEnableOption "automated system maintenance";

    monitoring = {
      enable = lib.mkEnableOption "system health monitoring";
      alerts = lib.mkEnableOption "health alert notifications";
      ntfyUrl = lib.mkOption {
        type = lib.types.str;
        default = "http://127.0.0.1:2586/homelab-alerts";
        description = "ntfy URL for health alert notifications";
      };
      secondaryNtfyUrlFile = lib.mkOption {
        type = lib.types.str;
        default = "";
        description = ''
          Path to a file containing a secondary ntfy URL, published to only
          when the publish to ntfyUrl fails: the primary channel shares this
          host's storage (ntfy state lives on a rpool dataset), so when the
          pool fills the local channel dies with it - exactly when disk
          alerts matter most. Failover covers a dead publisher only: a
          publish that succeeds still says nothing about delivery, so no
          number of channels helps a subscriber that never receives it.
          Keep the URL in a secret file: the topic name is
          password-equivalent. Empty disables the secondary publish.
        '';
      };

      # Crash forensics: on every boot, judge from a shutdown-time stamp
      # whether the previous boot reached shutdown.target. Its absence means
      # the boot died without any local trace - kernel panic, hardware
      # watchdog reset, or power loss - and pages through the same ntfy
      # routing as the other health alerts. Recovery machinery (watchdog,
      # deadman, boot counting) brings the host back but destroys the
      # evidence; this makes the death at least countable.
      detectUncleanShutdown = lib.mkEnableOption ''
        alerting when the previous boot ended without a clean shutdown
      '';
    };

    # Deferred restarts of network daemons during a nightly window. Hosts set
    # systemd.services.*.restartIfChanged = false for the daemons listed here,
    # so a daytime switch never drops the link; the restarts (and thus the
    # freshly updated binaries/configs) are applied once at night instead.
    deferredRestarts = {
      enable = lib.mkEnableOption "deferred network daemon restarts in a nightly window";
      services = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [];
        description = "Systemd units to restart in the nightly window instead of on every switch";
      };
      time = lib.mkOption {
        type = lib.types.str;
        default = "*-*-* 04:00:00";
        description = "OnCalendar schedule for the nightly maintenance window";
      };
      autoRebootForKernel = lib.mkEnableOption "auto-reboot in the window when a kernel update is pending";
      networkSanity = lib.mkOption {
        type = lib.types.nullOr (lib.types.submodule {
          options = {
            interface = lib.mkOption {
              type = lib.types.str;
              description = "Interface to verify after a networkd restart (e.g. eno1)";
            };
            address = lib.mkOption {
              type = lib.types.str;
              description = "Expected static address on the interface (e.g. 192.168.178.2/24)";
            };
            gateway = lib.mkOption {
              type = lib.types.str;
              description = "Gateway to ping after the networkd restart";
            };
            networkFile = lib.mkOption {
              type = lib.types.str;
              default = "/etc/systemd/network/10-eno1.network";
              description = "Networkd config file that must keep the static address/gateway";
            };
          };
        });
        default = null;
        description = "Sanity-gate parameters guarding the networkd restart";
      };
    };

    # Daily check that the lock-refresh CI (single flake.lock writer) actually
    # advanced the lock. GitHub runners cannot reach a LAN ntfy, so
    # workflow-side failure() steps cannot alert; this local watchdog closes
    # that gap - the Aug 2026 cron failures stayed unnoticed for two days
    # without it. It alerts on a real CI failure, a dead cron, or a lock that
    # stays behind the published channel past the staleness threshold.
    lockRefreshWatch = {
      enable = lib.mkEnableOption "daily watchdog for the lock-refresh CI workflow";
      repository = lib.mkOption {
        type = lib.types.str;
        default = "FelixSchausberger/nixos";
        description = "GitHub repository whose lock-refresh workflow is watched";
      };
      workflow = lib.mkOption {
        type = lib.types.str;
        default = "daily-updates.yml";
        description = "Workflow file checked for failures and staleness";
      };
      maxStalenessHours = lib.mkOption {
        type = lib.types.int;
        default = 168;
        description = ''
          Hours a newer nixos-unstable channel revision may exist before the
          lock is considered stale. The refresh job prefers Hydra and only
          self-builds after its grace window, so this bounds how long a cache
          outage can go unnoticed.
        '';
      };
      failureIssueLabel = lib.mkOption {
        type = lib.types.str;
        default = "daily-updates-failure";
        description = ''
          Label under which the daily CI's report-failure job tracks its
          failures; the watchdog quotes the tracking issue's latest
          Failure-class verdict in each alert. Empty disables the verdict
          lookup.
        '';
      };
    };
  };

  config = lib.mkIf config.modules.system.maintenance.enable {
    modules.system.securityHardening.enable = lib.mkDefault true;

    systemd = {
      services = {
        # Generic host-level health checks. Works on any NixOS host without
        # Prometheus. The Prometheus alert rules in modules/system/homelab/
        # monitoring.nix extend this with homelab-specific service monitoring
        # (Nextcloud, Immich, AdGuard, Postgres, Node exporter) via Prometheus
        # queries routed through Alertmanager with grouping and resolve
        # notifications.
        system-health-check = lib.mkIf config.modules.system.maintenance.monitoring.enable {
          description = "System health monitoring";
          # The boot-time unclean-shutdown judge reads the pstore record that
          # systemd-pstore moves during boot; a Persistent timer's boot
          # catchup can otherwise start before that move completes.
          after = ["systemd-pstore.service"];
          script = let
            alerts = config.modules.system.maintenance.monitoring.alerts;
          in ''
            set -eu

            # Service PATH lacks hostname(1) (nettools), so resolve the host
            # up front; alert titles must always identify the source host.
            host=$(${pkgs.nettools}/bin/hostname)

            # Routing: the local topic leads because these alerts are only
            # actionable while this host is up; the external topic (a file,
            # because the topic name is password-equivalent) is published to
            # only when the local publish fails - a full pool kills the local
            # ntfy exactly when disk alerts matter most.
            ${lib.optionalString alerts
              ((import ../../lib/ntfy-send.nix {inherit pkgs lib;}) {
                primary = config.modules.system.maintenance.monitoring.ntfyUrl;
                secondaryFile = config.modules.system.maintenance.monitoring.secondaryNtfyUrlFile;
              })}

            # Failed services are alerted by the Prometheus ServiceFailed rule
            # (node_systemd_unit_state); this stays as a local journal record.
            failed_services=$(${pkgs.systemd}/bin/systemctl --failed --no-legend | wc -l)
            if [[ $failed_services -gt 0 ]]; then
              echo "WARNING: $failed_services failed services detected"
              ${pkgs.systemd}/bin/systemctl --failed --no-legend
            fi

            # Crash forensics: a clean shutdown stamps clean-shutdown (the
            # ExecStop of clean-shutdown-marker). Judged once per boot - the
            # /run flag stops later runs of this hourly check from re-reading
            # the consumed stamp. A missing stamp while the arming stamp is
            # in place means the previous boot never reached shutdown.target:
            # kernel panic, hardware watchdog reset (an iTCO_wdt reset leaves
            # no panic record), or power loss. The arming stamp exists so the
            # first boot after deployment - before any clean shutdown has
            # stamped - stays silent instead of paging. Hosts without the
            # option do not install clean-shutdown-marker, so the check would
            # warn on every boot (WSL never reaches shutdown.target); it is
            # gated on the same option that installs the marker.
            stamp_dir=/var/lib/crash-detect
            if [[ "${
              if config.modules.system.maintenance.monitoring.detectUncleanShutdown
              then "1"
              else "0"
            }" -eq 1 && ! -f /run/unclean-shutdown-checked ]]; then
              : > /run/unclean-shutdown-checked
              if [[ ! -f $stamp_dir/armed ]]; then
                ${pkgs.coreutils}/bin/mkdir -p $stamp_dir
                : > $stamp_dir/armed
              elif [[ ! -f $stamp_dir/clean-shutdown ]]; then
                echo "WARNING: previous boot ended without a clean shutdown (crash, watchdog reset, or power loss)"
                ${lib.optionalString alerts ''
                            # Attach the panic evidence the pstore backend captured (the
                            # ramoops region on hosts that configure one; systemd-pstore
                            # moves the records into /var/lib/systemd/pstore at boot): the
                            # alert body itself carries the trace tail and the full record
                            # lands in /var/lib/crash-detect/last-panic-dmesg.
                            evidence=$(${panicEvidenceTail}/bin/panic-evidence-tail) || true
                            msg="Previous boot ended without reaching shutdown.target (panic, watchdog reset, or power loss). Correlate: Grafana logs (unit=netconsole-receiver), journalctl -b -1, wall power."
                            if [[ -n "''$evidence" ]]; then
                              msg="''$msg
              Panic record: /var/lib/crash-detect/last-panic-dmesg

              ''$evidence"
                            fi
                            ntfy_send "Unclean Shutdown on $host" "high" "warning" "''$msg"
            ''}
              else
                ${pkgs.coreutils}/bin/rm -f $stamp_dir/clean-shutdown
              fi
            fi

            # A loaded timer with no next elapse never fires again. Automated
            # deploys have left timers in this disarmed state while still
            # reporting active, silently dropping nightly maintenance windows.
            # Calendar-scheduled timers set NextElapseUSecRealtime,
            # monotonic-scheduled ones NextElapseUSecMonotonic; a disarmed
            # timer reports infinity/empty for both.
            #
            # systemd 261 defers rearming until the triggered service exits,
            # so both properties ALSO read empty between a timer elapsing and
            # its service finishing; those timers are healthy and skipped.
            # This check runs on the hour, the same second several hourly
            # timers fire.
            for unit in $(${pkgs.systemd}/bin/systemctl list-unit-files --type=timer --state=enabled --no-legend | ${pkgs.gawk}/bin/awk '{print $1}'); do
              rt_elapse=$(${pkgs.systemd}/bin/systemctl show "$unit" --property=NextElapseUSecRealtime --value)
              mono_elapse=$(${pkgs.systemd}/bin/systemctl show "$unit" --property=NextElapseUSecMonotonic --value)
              if [[ -z "$rt_elapse" && ( -z "$mono_elapse" || "$mono_elapse" == "infinity" ) ]]; then
                # A timer whose start condition is unmet (fstrim on WSL:
                # ConditionVirtualization=!container) is deliberately inert:
                # systemctl start succeeds but the unit stays dead, so the
                # rearm loop below would retry it on every run and page on a
                # timer that can never fire on this host. The condition belongs
                # to the triggered service; a timer without conditions always
                # reports "yes", which made this branch dead.
                condition=$(${pkgs.systemd}/bin/systemctl show "''${unit%.timer}.service" --property=ConditionResult --value)
                if [[ "$condition" == "no" ]]; then
                  continue
                fi
                # A timer that fired moments ago legitimately reports no next
                # elapse under systemd 261 until the triggered unit settles,
                # and this check runs on the hour - the same second several
                # timers fire. Skip recent triggers so a healthy timer is not
                # stopped and re-stamped as though it were disarmed.
                last_trigger=$(${pkgs.systemd}/bin/systemctl show "$unit" --property=LastTriggerUSec --value --timestamp=unix)
                last_trigger="''${last_trigger#@}"
                if [[ "$last_trigger" =~ ^[0-9]+$ ]] && (( $(date +%s) - last_trigger < 300 )); then
                  continue
                fi
                # Skip only while the triggered service is busy: oneshot
                # starts read SubState "start", Type=simple runs read
                # "running". A finished RemainAfterExit service settles at
                # "exited" and must NOT be skipped - that is exactly the
                # network-maintenance disarm case.
                svc_sub=$(${pkgs.systemd}/bin/systemctl show "''${unit%.timer}.service" --property=SubState --value)
                if [[ "$svc_sub" != "dead" && "$svc_sub" != "exited" && "$svc_sub" != "failed" ]]; then
                  continue
                fi
                echo "WARNING: timer $unit has no next elapse; attempting rearm"
                # A plain restart does not clear this corrupted state
                # (observed on systemd 261: still unarmed minutes later), and
                # starting a persistent timer with its stamp intact replays
                # the missed elapse immediately - an unwanted midday reboot
                # for the nightly window. Purging the stamp rearms cleanly
                # and waits for the next scheduled slot instead.
                ${pkgs.systemd}/bin/systemctl stop "$unit" || true
                rm -f "/var/lib/systemd/timers/stamp-$unit"
                rearmed=0
                if ${pkgs.systemd}/bin/systemctl start "$unit"; then
                  rt_after=$(${pkgs.systemd}/bin/systemctl show "$unit" --property=NextElapseUSecRealtime --value)
                  mono_after=$(${pkgs.systemd}/bin/systemctl show "$unit" --property=NextElapseUSecMonotonic --value)
                  if [[ -n "$rt_after" || ( -n "$mono_after" && "$mono_after" != "infinity" ) ]]; then
                    rearmed=1
                  fi
                fi
                # A successful rearm is remediation, not an incident: log it.
                # Only a failed rearm - a timer that will not fire again - is
                # worth paging for.
                if [[ $rearmed -eq 1 ]]; then
                  echo "Timer $unit rearmed automatically"
                fi
                ${lib.optionalString alerts ''
              if [[ $rearmed -eq 0 ]]; then
                ntfy_send "Timer Disarmed on $host" "high" "warning" "$unit has no scheduled elapse and automatic rearm failed. Run: sudo systemctl restart $unit"
              fi
            ''}
                if [[ $rearmed -eq 0 ]]; then
                  echo "ERROR: timer $unit could not be rearmed automatically"
                fi
              fi
            done

            # Disk space is alerted by the Prometheus FilesystemFull/Warn rules;
            # this stays as a local journal record. Every persistent filesystem
            # is checked, not just / and /nix: m920q fills datasets /per and
            # /home first, and on ZFS pool exhaustion zeroed avail shows up on
            # all datasets at once (2026-09-15).
            filesystems="$(df -B1 -l --output=fstype,pcent,avail,target | grep -E '^(zfs|ext[234]|btrfs|xfs|f2fs|vfat)[[:space:]]+')"
            while IFS= read -r line; do
              read -r pcent avail mount < <(${pkgs.gawk}/bin/awk '{print $2,$3,$4}' <<< "$line")
              # df's pcent field carries the sign ("67%"); strip it so the -ge
              # comparison below is arithmetic, not a bash syntax error.
              pcent="''${pcent%\%}"
              # ZFS exposes old snapshots as mountable dfs (read-only views
              # at <dataset>/.zfs/snapshot); they share the same pool and must
              # not double-count the live filesystem.
              if [[ "$mount" == *".zfs/"* ]]; then continue; fi
              # Read-only filesystems cannot be cleaned or grown from this
              # host. WSL mounts its kernel headers as a 100%-full read-only
              # ext4 image, so reporting it would page on every check for a
              # state no action can change.
              if ${pkgs.util-linux}/bin/findmnt -no OPTIONS --target "$mount" 2>/dev/null | ${pkgs.gnugrep}/bin/grep -qE '(^|,)ro(,|$)'; then continue; fi
              if [[ $pcent -ge 90 ]]; then
                avail_gib=$((avail / (1024 * 1024 * 1024)))
                if [[ $pcent -ge 95 ]]; then
                  echo "ERROR: $mount is $pcent% full ($avail_gib GiB free)"
                else
                  echo "WARNING: $mount is $pcent% full ($avail_gib GiB free)"
                fi
              fi
            done <<< "$filesystems"

            # Check for old generations. The nix calls in this script run
            # config.nix.package, not pkgs.nix: /etc/nix/nix.conf is written by
            # Determinate Nix and holds settings only its own nix knows, so
            # nixpkgs' nix logs two "unknown setting" warnings on every
            # invocation — noise on each check, cleanup, and metadata fetch.
            generation_count=$(${config.nix.package}/bin/nix-env -p /nix/var/nix/profiles/system --list-generations | wc -l)
            if [[ $generation_count -gt 10 ]]; then
              echo "INFO: $generation_count system generations present (consider cleanup)"
            fi

            # Memory pressure is alerted by the Prometheus MemoryPressure rule
            # (node_memory_MemAvailable_bytes); this stays as a journal record.
            mem_usage=$(${pkgs.procps}/bin/free | grep Mem | ${pkgs.gawk}/bin/awk '{printf "%.0f", $3/$2 * 100.0}')
            if [[ $mem_usage -gt 90 ]]; then
              echo "WARNING: Memory usage is $mem_usage%"
            fi

            # CPU package temperature is alerted by the Prometheus CpuTemperature
            # rule (node_thermal_zone_temp); this stays as a journal record.
            # >=90 C indicates cooling failure (fan or dust); hardware still
            # throttles at Tjmax (~100 C), so this is an early warning. Only
            # x86_pkg_temp exists on Intel hosts; other platforms - and WSL,
            # which has no thermal class at all - are skipped. The glob stays
            # literal when no zone exists, so test the file before reading it
            # under set -e.
            pkg_temp=0
            for zone in /sys/class/thermal/thermal_zone*; do
              [[ -e "$zone/type" ]] || continue
              if [[ "$(<"$zone/type")" == x86_pkg_temp ]]; then
                t=$(<"$zone/temp")
                if [[ $t -gt $pkg_temp ]]; then pkg_temp=$t; fi
              fi
            done
            if [[ $pkg_temp -ge 90000 ]]; then
              echo "WARNING: CPU package temperature is $((pkg_temp / 1000)) C"
            fi

            # Kernel update pending (deployed but not booted): reboot required. On
            # hosts with autoRebootForKernel the nightly window handles the reboot.
            # The kernel path alone is not the full trigger space: boot.kernelParams
            # changes ride the kernel-params file, leave the kernel store path
            # untouched, and stay inert until a reboot. The file is a
            # whitespace-separated kernel cmdline fragment; compare it
            # word-deduplicated because module param assignment is last-wins:
            # reordering alone changes nothing, but any added, removed, or
            # changed word alerts (observed 2026-10: a ZFS ARC cap change sat
            # deployed-and-inactive on m920q for weeks with the same kernel
            # binary and no alert).
            kernel_dirty=0
            params_dirty=0
            if [[ "$(readlink -f /run/current-system/kernel 2>/dev/null)" != "$(readlink -f /run/booted-system/kernel 2>/dev/null)" ]]; then
              kernel_dirty=1
            fi
            if [[ -f /run/current-system/kernel-params && -f /run/booted-system/kernel-params ]] && ! ${pkgs.diffutils}/bin/cmp -s <(${pkgs.gnugrep}/bin/grep -aoE '[^[:blank:][:cntrl:]]+' /run/current-system/kernel-params | ${pkgs.coreutils}/bin/sort -u) <(${pkgs.gnugrep}/bin/grep -aoE '[^[:blank:][:cntrl:]]+' /run/booted-system/kernel-params | ${pkgs.coreutils}/bin/sort -u); then
              params_dirty=1
            fi
            if [[ $kernel_dirty -eq 1 || $params_dirty -eq 1 ]]; then
              echo "WARNING: kernel update deployed but not booted (reboot pending)"
              ${lib.optionalString alerts ''
              if [[ ! -f /run/reboot-pending-notified ]]; then
                : > /run/reboot-pending-notified
                ntfy_send "Reboot Pending on $host" "default" "warning" "Kernel or kernel-params change deployed but not booted. Run: sudo reboot"
              fi
            ''}
            fi

            # ZFS health check (if ZFS is available). A host can carry the
            # zpool binary without a loadable module (WSL does), so a failed
            # probe is an informational skip, not a health-check failure.
            if command -v zpool >/dev/null 2>&1; then
              if ! zpool_status=$(zpool status -x 2>&1); then
                echo "INFO: zpool status unavailable: $zpool_status"
                zpool_status=""
              fi
              if [[ -n "$zpool_status" && "$zpool_status" != "all pools are healthy" ]]; then
                echo "WARNING: ZFS pool health issues detected:"
                echo "$zpool_status"
                ${lib.optionalString alerts ''
              ntfy_send "ZFS Pool Issue on $host" "urgent" "warning" "$zpool_status"
            ''}
              fi
            fi

            # Prometheus textfile metric behind the managed-GC tripwire:
            # counts determinate-nixd runs in the last 90 min, which stays at
            # 0 while garbageCollector.strategy is "disabled". Scoped via
            # SYSLOG_IDENTIFIER: the process's _COMM is `nix`, so an
            # unfiltered grep also matches interactive `nh` runs and the
            # nixos-cleanup service, both of which collect legitimately.
            # Written atomically; node_exporter scans the
            # --collector.textfile.directory.
            if [[ -d /var/lib/node-exporter/textfile ]]; then
              gc_runs=$(${pkgs.systemd}/bin/journalctl --since "-90 minutes" --no-pager SYSLOG_IDENTIFIER=determinate-nixd 2>/dev/null | ${pkgs.gnugrep}/bin/grep -cE "finding garbage collector roots" || true)
              gc_file="$(mktemp /var/lib/node-exporter/textfile/.nixd-gc.XXXXXX)"
              {
                echo "# TYPE nixd_gc_runs_last_90min gauge"
                echo "nixd_gc_runs_last_90min $gc_runs"
              } > "$gc_file"
              chmod 644 "$gc_file"
              mv "$gc_file" /var/lib/node-exporter/textfile/nixd-gc.prom
            fi

            echo "Health check completed at $(date)"
          '';
          serviceConfig = {
            Type = "oneshot";
            User = "root";
            Group = "root";
          };
          # The script calls zpool through PATH; without the package the
          # `command -v zpool` guard silently skipped the whole ZFS check.
          path = [pkgs.zfs];
        };

        # Crash forensics: stamps a file at every clean shutdown, consumed by
        # the boot-time check in system-health-check. A plain unit already
        # carries the default Conflicts=shutdown.target and
        # Before=shutdown.target, so ExecStop runs during teardown of every
        # clean shutdown (reboot, poweroff, halt). restartIfChanged=false: a
        # restart during a switch would run ExecStop mid-runtime and stamp a
        # "clean shutdown" while the system keeps running, masking a later
        # death.
        clean-shutdown-marker = lib.mkIf (config.modules.system.maintenance.monitoring.enable && config.modules.system.maintenance.monitoring.detectUncleanShutdown) {
          description = "Stamp clean shutdowns for the unclean-shutdown detector";
          wantedBy = ["multi-user.target"];
          restartIfChanged = false;
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            ExecStart = "${pkgs.coreutils}/bin/true";
            ExecStop = "${pkgs.coreutils}/bin/touch /var/lib/crash-detect/clean-shutdown";
          };
        };

        nixos-cleanup = {
          description = "Automated NixOS cleanup";
          script = ''
            set -eu

            echo "Starting automated cleanup..."

            # Clean old generations (keep last 5)
            ${config.nix.package}/bin/nix-env -p /nix/var/nix/profiles/system --delete-generations +5

            # Garbage collect with automatic confirmation
            ${config.nix.package}/bin/nix store gc

            # No `nix store optimise`: nix.settings.auto-optimise-store already
            # keeps new paths hardlinked, and the built-in
            # systemd-tmpfiles-clean.timer (already configured with the same
            # excludes) covers the tmpfiles sweep.

            echo "Cleanup completed at $(date)"
          '';
          unitConfig.DefaultDependencies = false;
          serviceConfig = {
            Type = "oneshot";
            User = "root";
            Group = "root";
            Nice = 19;
            IOSchedulingClass = "idle";
            # A full-store collect-garbage pass scans every path (~80k on m920q)
            # before deleting anything, so it regularly needs more than the
            # ten minutes this unit used to allow; a timeout kill leaves the
            # unit failed and the store half-swept until the next daily slot.
            TimeoutStartSec = 3600;
          };
        };

        # Nightly maintenance: apply deferred network daemon restarts and, when a
        # kernel update is pending, reboot. Runs at 04:00 so network restarts never
        # interrupt daytime use. The networkd restart is gated by a pre-check (the
        # static network file must still set the LAN IP/gateway) and a post-check
        # (address present + gateway reachable); on failure the config is rolled back
        # to the booted generation and the daemon restarted.
        network-maintenance = lib.mkIf config.modules.system.maintenance.deferredRestarts.enable {
          description = "Nightly network maintenance (deferred restarts and pending reboot)";
          after = ["multi-user.target"];
          wants = ["multi-user.target"];
          script = let
            restartServices = config.modules.system.maintenance.deferredRestarts.services;
            sanity = config.modules.system.maintenance.deferredRestarts.networkSanity;
            ntfyUrl = config.modules.system.maintenance.monitoring.ntfyUrl;
          in ''
            set -euo pipefail
            echo "=== maintenance window started at $(date) ==="

            rollback_network_config() {
              rm -rf /etc/systemd/network
              mkdir -p /etc/systemd/network
              cp -a /run/booted-system/etc/systemd/network/. /etc/systemd/network/
              ${pkgs.systemd}/bin/systemctl restart systemd-networkd || true
              ${pkgs.curl}/bin/curl -s -o /dev/null \
                -H "Title: network-maintenance rollback" -H "Priority: urgent" -H "Tags: warning,cd" \
                -d "network config rolled back to booted generation after failed networkd restart" \
                "${ntfyUrl}" || true
            }

            list=(${lib.concatStringsSep " " restartServices})
            networkd_ok=1

            if [[ " ''${list[*]} " == *" systemd-networkd "* ]]; then
              ${lib.optionalString (sanity != null) ''
              cfg="${sanity.networkFile}"
              if [[ ! -f "$cfg" ]] \
                || ! grep -qs "Address=${sanity.address}" "$cfg" \
                || ! grep -qs "Gateway=${sanity.gateway}" "$cfg"; then
                echo "ERROR: $cfg no longer sets ${sanity.address} via ${sanity.gateway}; skipping networkd restart" >&2
                ${pkgs.curl}/bin/curl -s -o /dev/null \
                  -H "Title: network-maintenance blocked" -H "Priority: urgent" -H "Tags: warning,cd" \
                  -d "networkd restart aborted: $cfg missing static IP/gateway" \
                  "${ntfyUrl}" || true
                networkd_ok=0
              elif ${pkgs.systemd}/bin/systemctl restart systemd-networkd; then
                ok=0
                for _ in $(seq 1 40); do
                  if ${pkgs.iproute2}/bin/ip -4 addr show "${sanity.interface}" 2>/dev/null | grep -q "${sanity.address}" \
                    && ${pkgs.iputils}/bin/ping -c1 -W1 "${sanity.gateway}" >/dev/null 2>&1; then
                    ok=1
                    break
                  fi
                  sleep 1
                done
                if [[ $ok -eq 0 ]]; then
                  echo "WARN: networkd restarted but ${sanity.interface} did not regain ${sanity.address}; rolling back network config" >&2
                  rollback_network_config
                  networkd_ok=0
                fi
              else
                echo "WARN: systemd-networkd failed to restart; rolling back network config" >&2
                rollback_network_config
                networkd_ok=0
              fi
            ''}
              ${lib.optionalString (sanity == null) ''
              # No sanity-gate configured: restart blindly (pre-check skipped).
              ${pkgs.systemd}/bin/systemctl restart systemd-networkd || networkd_ok=0
            ''}
            fi

            # Deferred daemons other than networkd (resolved, tailscaled, ...).
            for s in "''${list[@]}"; do
              [[ "$s" == "systemd-networkd" ]] && continue
              ${pkgs.systemd}/bin/systemctl restart "$s" || echo "WARN: restart $s failed" >&2
            done

            ${lib.optionalString config.modules.system.maintenance.deferredRestarts.autoRebootForKernel ''
              # Apply a pending kernel update only if the network came back cleanly.
              if [[ "$networkd_ok" -eq 1 ]] \
                && [[ "$(readlink -f /run/current-system/kernel 2>/dev/null)" != "$(readlink -f /run/booted-system/kernel 2>/dev/null)" ]]; then
                # Flush the zellij session serialization tail (runs every 1 s) to
                # disk so the next attach can resurrect from a fresh snapshot.
                echo "flushing zellij session data before reboot"
                ${pkgs.coreutils}/bin/sync
                echo "kernel update pending; rebooting to apply"
                ${pkgs.systemd}/bin/systemctl reboot
              fi
            ''}

            # A failed restore has to reach systemd: the ntfy alert leaves over
            # the same network that just failed, and `systemctl --failed` plus
            # the vitals health score are what an operator sees first.
            if [[ "$networkd_ok" -ne 1 ]]; then
              echo "ERROR: the network was not restored to a healthy state" >&2
              exit 1
            fi

            echo "=== maintenance window finished at $(date) ==="
          '';
          serviceConfig = {
            Type = "oneshot";
            # No RemainAfterExit: an active-exited oneshot turns every later
            # timer fire into a no-op (observed 2026-08-21..25, nightly runs
            # silently skipped). Returning to inactive keeps each fire fresh.
            User = "root";
            Group = "root";
            TimeoutStartSec = 600;
          };
        };

        # Watches the lock-refresh CI daily from this host: the workflow runs
        # on GitHub runners, which cannot reach a LAN ntfy, so failure-only
        # alerting at the source is impossible and this unit carries it.
        # Queries the last completed run via the unauthenticated GitHub API
        # (the repository is public; a handful of calls a day is far below
        # the rate limit) and alerts when it failed or never ran, and -
        # independent of the run outcome - when the flake's nixpkgs has
        # fallen behind the published channel. The schedule can fire late or
        # be skipped entirely, so the run's age, not the clock, decides
        # whether the cron died; 06:30 local merely sits one slot after the
        # 05:00 UTC cron.
        lock-refresh-watchdog = lib.mkIf config.modules.system.maintenance.lockRefreshWatch.enable {
          description = "Watchdog for the daily lock-refresh CI workflow";
          after = ["network-online.target"];
          wants = ["network-online.target"];
          script = let
            cfgWatch = config.modules.system.maintenance.lockRefreshWatch;
            ntfyUrl = config.modules.system.maintenance.monitoring.ntfyUrl;
          in ''
            set -euo pipefail

            # GitHub JSON calls: name the failing input and quote its head
            # instead of letting jq die with a bare parse error.
            run_json_ok() {
              printf '%s' "$1" | ${pkgs.jq}/bin/jq -e 'type == "object"' >/dev/null 2>&1
            }

            api="https://api.github.com/repos/${cfgWatch.repository}/actions/workflows/${cfgWatch.workflow}/runs?per_page=5"
            response=$(${pkgs.curl}/bin/curl -sf \
              -H "Accept: application/vnd.github+json" "$api") \
              || { echo "WARN: GitHub API unreachable; watchdog check skipped" >&2; exit 0; }
            if ! run_json_ok "$response"; then
              echo "ERROR: GitHub API response is not JSON: $(printf '%s' "$response" | head -c 200)" >&2
              exit 1
            fi
            run=$(printf '%s' "$response" | ${pkgs.jq}/bin/jq -r \
              '[.workflow_runs[] | select(.status == "completed")][0] // empty')

            run_ok=0
            run_msg=""
            conclusion=""
            run_id=""
            run_age_hours=0
            if [[ -z "$run" ]]; then
              run_msg="No completed ${cfgWatch.workflow} run found; cron may be disabled"
              echo "ERROR: $run_msg" >&2
            else
              conclusion=$(printf '%s' "$run" | ${pkgs.jq}/bin/jq -r .conclusion)
              run_id=$(printf '%s' "$run" | ${pkgs.jq}/bin/jq -r .id)
              run_age_hours=$(( ($(date +%s) - $(printf '%s' "$run" | ${pkgs.jq}/bin/jq -r '.created_at | fromdateiso8601')) / 3600 ))
              if [[ "$run_age_hours" -gt 26 ]]; then
                run_msg="Latest completed run ($run_id) is $run_age_hours hours old; cron did not fire"
                echo "ERROR: latest lock-refresh run ($run_id) is $run_age_hours h old" >&2
              elif [[ "$conclusion" == "success" ]]; then
                run_ok=1
              else
                # Cache misses exit 0 now (the workflow waits for Hydra and
                # builds the gap only after its grace window), so a
                # non-success run is a genuine failure: nix flake update,
                # namaka, or the warm-up build.
                run_msg="Run $run_id concluded '$conclusion'; flake.lock is stale until fixed. Check: gh run view $run_id -R ${cfgWatch.repository} --log-failed"
                echo "ERROR: lock-refresh run $run_id concluded '$conclusion'" >&2
              fi
            fi

            # Locked-rev and channel state, read before any alert so a
            # failure alert still answers "how far behind is the base": a
            # red run must not hide the staleness dimension (a channel can
            # hold the fixed drv for days while runs stay red). Capture
            # stdout only: nix logs progress and configuration warnings on
            # stderr, and a merged stream would be non-JSON. `nix flake
            # metadata` also proves both sources are fetchable, stronger
            # than parsing the raw files. Node ids are de-duplicated with
            # numeric suffixes, so the nixpkgs this flake evaluates with is
            # whichever id the root node maps to; the bare
            # .locks.nodes.nixpkgs entry can belong to a transitive input
            # and measure an unrelated pin's age.
            locked_rev=""
            lock_age_hours=""
            channel_rev=""
            channel_age_hours=""
            locked_json=$(${config.nix.package}/bin/nix flake metadata --json \
                 "github:${cfgWatch.repository}/main" 2>/dev/null) || true
            if [[ -n "$locked_json" ]] && run_json_ok "$locked_json"; then
              locked_rev=$(printf '%s' "$locked_json" | ${pkgs.jq}/bin/jq -r \
                '.locks.nodes[.locks.nodes.root.inputs.nixpkgs].locked.rev // empty')
              locked_ts=$(printf '%s' "$locked_json" | ${pkgs.jq}/bin/jq -r \
                '.locks.nodes[.locks.nodes.root.inputs.nixpkgs].locked.lastModified // empty')
              if [[ "$locked_ts" =~ ^[0-9]+$ ]]; then
                lock_age_hours=$(( ($(date +%s) - locked_ts) / 3600 ))
              fi
            fi
            channel_json=$(${config.nix.package}/bin/nix flake metadata --json \
              "tarball+https://channels.nixos.org/nixos-unstable/nixexprs.tar.xz" 2>/dev/null) || true
            if [[ -n "$channel_json" ]] && run_json_ok "$channel_json"; then
              channel_rev=$(printf '%s' "$channel_json" | ${pkgs.jq}/bin/jq -r '.revision // empty')
              channel_ts=$(printf '%s' "$channel_json" | ${pkgs.jq}/bin/jq -r '.locked.lastModified // empty')
              if [[ "$channel_ts" =~ ^[0-9]+$ ]]; then
                channel_age_hours=$(( ($(date +%s) - channel_ts) / 3600 ))
              fi
            fi

            sit_rep="nixpkgs base: unknown"
            if [[ -n "$locked_rev" ]]; then
              sit_rep="nixpkgs base: $locked_rev"
              if [[ -n "$lock_age_hours" ]]; then
                sit_rep+=" ($lock_age_hours h)"
              fi
              if [[ -n "$channel_rev" ]]; then
                sit_rep+=", channel: $channel_rev"
                if [[ -n "$channel_age_hours" ]]; then
                  sit_rep+=" ($channel_age_hours h)"
                fi
              fi
            fi

            # The CI's report-failure job tracks every failing run in a
            # GitHub issue under the label below, closing it after the next
            # green run; its latest Failure-class line names the failing drv
            # and who owns the next move (repo config vs nixpkgs source
            # build) without leaving the phone. Best effort: an unreachable
            # API only drops this line from the alert.
            verdict_ctx=""
            watch_label="${cfgWatch.failureIssueLabel}"
            if [[ -n "$watch_label" && "$run_ok" -eq 0 && -n "$run" ]]; then
              issue_json=$(${pkgs.curl}/bin/curl -sf \
                -H "Accept: application/vnd.github+json" \
                "https://api.github.com/repos/${cfgWatch.repository}/issues?labels=${cfgWatch.failureIssueLabel}&state=open&per_page=3") || issue_json=""
              issue_number=$(printf '%s' "$issue_json" | ${pkgs.jq}/bin/jq -r '.[0].number // empty' 2>/dev/null) || issue_number=""
              if [[ -n "$issue_number" ]]; then
                comments_json=$(${pkgs.curl}/bin/curl -sf \
                  -H "Accept: application/vnd.github+json" \
                  "https://api.github.com/repos/${cfgWatch.repository}/issues/$issue_number/comments?per_page=30") || comments_json=""
                comment_body=$(printf '%s' "$comments_json" | ${pkgs.jq}/bin/jq -r 'sort_by(.created_at) | .[-1].body // empty' 2>/dev/null) || comment_body=""
                class_line=$(printf '%s\n' "$comment_body" | ${pkgs.gnused}/bin/sed -n 's/^\*\*Failure class:\*\* //p' | head -1)
                if [[ -n "$class_line" ]]; then
                  verdict_ctx="Tracking #$issue_number verdict: $class_line"
                fi
              fi
            fi

            # One gauge per side of the compare, into the node exporter's
            # textfile directory: Grafana charts the drift without scraping
            # GitHub.
            metrics_dir="/var/lib/node-exporter/textfile"
            if [[ -d "$metrics_dir" && (-n "$lock_age_hours" || -n "$channel_age_hours") ]]; then
              mfile="$(mktemp "$metrics_dir/.lock-age.XXXXXX" 2>/dev/null)" || mfile=""
              if [[ -n "$mfile" ]]; then
                {
                  echo "# TYPE nixos_lock_nixpkgs_age_hours gauge"
                  if [[ -n "$lock_age_hours" ]]; then
                    echo "nixos_lock_nixpkgs_age_hours $lock_age_hours"
                  fi
                  echo "# TYPE nixos_channel_nixpkgs_age_hours gauge"
                  if [[ -n "$channel_age_hours" ]]; then
                    echo "nixos_channel_nixpkgs_age_hours $channel_age_hours"
                  fi
                } > "$mfile"
                chmod 0644 "$mfile"
                mv -f "$mfile" "$metrics_dir/nix_lock_age.prom"
              fi
            fi

            if [[ "$run_ok" -eq 1 ]]; then
              # A succeeded run still does not mean freshness: cache
              # coverage can keep every run on its wait path, so a healthy
              # verdict comes from the locked rev sitting behind the
              # published channel past the threshold.
              if [[ -n "$channel_rev" && -n "$lock_age_hours" && "$channel_rev" != "$locked_rev" && "$lock_age_hours" -ge ${toString cfgWatch.maxStalenessHours} ]]; then
                echo "ERROR: lock pinned to $locked_rev for $lock_age_hours h while channel is at $channel_rev" >&2
                ${pkgs.curl}/bin/curl -s -o /dev/null \
                  -H "Title: Lock refresh stale on ${cfgWatch.repository}" \
                  -H "Priority: high" -H "Tags: warning,cd" \
                  -d "Channel moved to $channel_rev but flake.lock sits at $locked_rev ($lock_age_hours h old); cache coverage likely unmet" \
                  "${ntfyUrl}" || true
              else
                echo "Lock refresh healthy: run $run_id succeeded; $sit_rep"
              fi
            else
              # Failure-class alerts keep their titles and gain the base
              # context plus the tracking issue's verdict, so the page
              # answers "how bad and whose turn is it" at a glance.
              alert_title="Lock refresh failed on ${cfgWatch.repository}"
              if [[ -z "$run" || "$run_age_hours" -gt 26 ]]; then
                alert_title="Lock refresh missing on ${cfgWatch.repository}"
              fi
              body="$run_msg | $sit_rep"
              if [[ -n "$verdict_ctx" ]]; then
                body+=" | $verdict_ctx"
              fi
              ${pkgs.curl}/bin/curl -s -o /dev/null \
                -H "Title: $alert_title" \
                -H "Priority: high" -H "Tags: warning,cd" \
                -d "$body" \
                "${ntfyUrl}" || true
            fi
          '';
          serviceConfig = {
            Type = "oneshot";
            User = "root";
            Group = "root";
            TimeoutStartSec = 120;
          };
        };
      };

      timers = {
        system-health-check = lib.mkIf config.modules.system.maintenance.monitoring.enable {
          description = "Timer for system health monitoring";
          wantedBy = ["timers.target"];
          timerConfig = {
            OnCalendar = "hourly";
            Persistent = true;
          };
        };

        nixos-cleanup = {
          description = "Timer for automated NixOS cleanup";
          wantedBy = ["timers.target"];
          after = ["multi-user.target"];
          timerConfig = {
            # Daily, in awake hours: managed GC is disabled (sops-common), so
            # this service is the scheduled reclaim path for the store and for
            # stale generations. One weekly slot is easy to lose - a reboot
            # six minutes after the Sunday trigger skipped the entire week
            # (m920q, 2026-09-27) - while a missed daily slot costs a day of
            # debris. 11:00 stays clear of m920q's 00:00-09:00 quiet window.
            OnCalendar = "*-*-* 11:00:00";
            # Non-persistent: a missed slot stays missed instead of bursting
            # at boot into the nightly quiet window.
            Persistent = false;
            RandomizedDelaySec = "30min";
          };
        };

        network-maintenance = lib.mkIf config.modules.system.maintenance.deferredRestarts.enable {
          description = "Timer for nightly network maintenance";
          wantedBy = ["timers.target"];
          timerConfig = {
            OnCalendar = config.modules.system.maintenance.deferredRestarts.time;
            Persistent = true;
            RandomizedDelaySec = "5min";
          };
        };

        lock-refresh-watchdog = lib.mkIf config.modules.system.maintenance.lockRefreshWatch.enable {
          description = "Timer for the daily lock-refresh CI watchdog";
          wantedBy = ["timers.target"];
          after = ["multi-user.target"];
          timerConfig = {
            # 06:30 local, one frequent slot after the workflow's 05:00 UTC
            # (= 06:00 CET) cron: the schedule is not trusted to land before
            # this (it drifts and skips), so the run-age check and not the
            # wall clock carries the dead-cron verdict.
            OnCalendar = "*-*-* 06:30:00";
            Persistent = true;
            RandomizedDelaySec = "10min";
          };
        };
      };
    };

    # Log rotation improvements
    services.logrotate = {
      enable = true;
      settings = {
        header = {
          dateext = true;
          compress = true;
          delaycompress = true;
          missingok = true;
          notifempty = true;
          create = "0644 root root";
        };

        "/var/log/nixos/*" = {
          rotate = 7;
          daily = true;
          maxage = 30;
        };
      };
    };
  };
}
