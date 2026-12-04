# The OpenCode shared server is a user unit, so the node exporter's systemd
# collector cannot see it. This timer queries the user manager, counts OOM
# kills and automatic restarts in the journal, and publishes them through the
# textfile collector so the normal Prometheus rules can page on them.
{
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.modules.system.opencodeHealth;
  monitoring = config.modules.system.homelab.monitoring;
  textfileDirectory = "/var/lib/node-exporter/textfile";
  stateDirectory = "opencode-web-health";
  unit = "opencode-web.service";

  health = pkgs.writeShellApplication {
    name = "opencode-web-health";
    runtimeInputs = with pkgs; [
      coreutils
      gawk
      gnugrep
      gnused
      jq
      systemd
    ];
    text = ''
      set -euo pipefail

      unit=${lib.escapeShellArg unit}
      user=${lib.escapeShellArg cfg.user}
      state="/var/lib/${stateDirectory}"
      metrics=${lib.escapeShellArg "${textfileDirectory}/opencode-web.prom"}

      mkdir -p "$state"

      cursor="$(cat "$state/cursor" 2>/dev/null || true)"
      if [ -z "$cursor" ]; then
        # Start at the current head so the first run does not replay old OOMs.
        cursor="$(${pkgs.systemd}/bin/journalctl -n 0 --show-cursor -o cat 2>/dev/null | ${pkgs.gnused}/bin/sed -n 's/^-- cursor: //p' | ${pkgs.coreutils}/bin/tail -n1)"
      fi

      events=""
      new_cursor=""
      if [ -n "$cursor" ]; then
        events="$(${pkgs.systemd}/bin/journalctl --no-pager --after-cursor "$cursor" --show-cursor -o cat 2>/dev/null || true)"
        new_cursor="$(printf '%s\n' "$events" | ${pkgs.gnused}/bin/sed -n 's/^-- cursor: //p' | ${pkgs.coreutils}/bin/tail -n1)"
      fi

      oom="$(cat "$state/oom-kills" 2>/dev/null || echo 0)"
      restarts="$(cat "$state/restarts" 2>/dev/null || echo 0)"
      oom=$((oom + $(printf '%s\n' "$events" | ${pkgs.gnugrep}/bin/grep -c "opencode-web.service: The kernel OOM killer killed" || true)))
      restarts=$((restarts + $(printf '%s\n' "$events" | ${pkgs.gnugrep}/bin/grep -c "opencode-web.service: Scheduled restart job" || true)))
      printf '%s' "$oom" > "$state/oom-kills"
      printf '%s' "$restarts" > "$state/restarts"
      if [ -n "$new_cursor" ]; then
        printf '%s' "$new_cursor" > "$state/cursor"
      elif [ -n "$cursor" ]; then
        printf '%s' "$cursor" > "$state/cursor"
      fi

      up=0
      active="$(${pkgs.systemd}/bin/systemctl --user -M "$user@.host" show "$unit" -p ActiveState --value 2>/dev/null || true)"
      [ "$active" = "active" ] && up=1

      tmp="$(mktemp "$(dirname "$metrics")/.opencode-web.XXXXXX")"
      trap 'rm -f "$tmp"' EXIT
      {
        printf '# HELP opencode_web_up Whether the shared OpenCode server is active.\n'
        printf '# TYPE opencode_web_up gauge\n'
        printf 'opencode_web_up %s\n' "$up"
        printf '# HELP opencode_web_oom_kills_total OOM kills observed in the shared OpenCode server cgroup.\n'
        printf '# TYPE opencode_web_oom_kills_total counter\n'
        printf 'opencode_web_oom_kills_total %s\n' "$oom"
        printf '# HELP opencode_web_restarts_total Automatic restarts of the shared OpenCode server.\n'
        printf '# TYPE opencode_web_restarts_total counter\n'
        printf 'opencode_web_restarts_total %s\n' "$restarts"
        printf '# HELP opencode_web_last_check_timestamp_seconds Last healthcheck run.\n'
        printf '# TYPE opencode_web_last_check_timestamp_seconds gauge\n'
        printf 'opencode_web_last_check_timestamp_seconds %s\n' "$(date +%s)"
      } > "$tmp"
      chmod 0644 "$tmp"
      mv "$tmp" "$metrics"
    '';
  };
in {
  options.modules.system.opencodeHealth = {
    enable = lib.mkEnableOption "restart and OOM alerts for the OpenCode shared server";

    user = lib.mkOption {
      type = lib.types.str;
      default = config.hostConfig.user;
      description = "User whose systemd manager owns the OpenCode shared server";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = monitoring.enable && monitoring.alerting.enable;
        message = "modules.system.opencodeHealth needs the monitoring stack with alerting enabled";
      }
    ];

    # The rules live in the monitoring module so they share one Prometheus
    # rule file with the other host checks.
    modules.system.homelab.monitoring.alerting.opencodeWebHealth = true;

    systemd.services.opencode-web-health = {
      description = "Publish OpenCode shared-server restart and OOM metrics";
      serviceConfig = {
        Type = "oneshot";
        ExecStart = lib.getExe health;
        StateDirectory = stateDirectory;
        StateDirectoryMode = "0700";
        ReadWritePaths = [textfileDirectory];
      };
    };

    systemd.timers.opencode-web-health = {
      wantedBy = ["timers.target"];
      timerConfig = {
        OnBootSec = "2min";
        OnUnitActiveSec = "60s";
        Unit = "opencode-web-health.service";
      };
    };
  };
}
