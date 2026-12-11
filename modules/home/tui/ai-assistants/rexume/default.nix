{
  config,
  inputs,
  lib,
  pkgs,
  ...
}: let
  cfg = config.tui.rexume;
  system = pkgs.stdenv.hostPlatform.system;

  # Reports live under the Rexume state directory, outside every jj workspace.
  # `rexume export` records each task's archive time, so a report is removed
  # only after its task is archived plus the grace period. Keeping the prune
  # here ties retention to the same state the daemon owns; the script is tested
  # directly in flake-parts/dev.nix.
  rexumeReportsPrune = pkgs.writeShellApplication {
    name = "rexume-reports-prune";
    runtimeInputs = [pkgs.coreutils pkgs.jq];
    text = builtins.readFile ../../../../../tools/scripts/rexume-reports-prune.sh;
  };
in {
  options.tui.rexume = {
    enable = lib.mkEnableOption "Rexume task orchestration for Rex";

    package = lib.mkOption {
      type = lib.types.package;
      default = inputs.self.packages.${system}.rexume;
      defaultText = lib.literalExpression "inputs.self.packages.${pkgs.stdenv.hostPlatform.system}.rexume";
      description = "Rexume package used by the daemon and the OpenCode plugin";
    };

    pluginDirectory = lib.mkOption {
      type = lib.types.str;
      readOnly = true;
      default = "${config.xdg.configHome}/opencode/rexume";
      description = "Client-only OpenCode plugin directory registered in cli.json";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        # The daemon watches the local Rex server's panes and processes; a
        # client-only host has neither, so Rexume belongs on the server host.
        assertion = config.tui.rex.server.enable;
        message = "tui.rexume needs the local Rex server; enable tui.rex.server on the same host";
      }
    ];

    # The CLI requires REX_SERVER, and the profile binary is hidden from agent
    # tool shells because the dev shell replaces PATH. One wrapper in
    # ~/.local/bin, the directory Rex already puts on terminal and agent PATHs,
    # supplies the socket and the package. The daemon still execs the package
    # directly.
    #
    # A tool shell can inherit the REX_BLOCK of the pane where its TUI was
    # launched, which is stale after the session moves to another pane. The
    # rex-seat TUI plugin records which pane shows each open session; prefer
    # that claim even when REX_BLOCK is set, keep the inherited block when no
    # claim exists, and refuse an ambiguous claim rather than bind a task to
    # the wrong pane.
    home.file.".local/bin/rexume".source = pkgs.writeShellScript "rexume" ''
      set -eu

      export REX_SERVER="''${REX_SERVER:-unix:///run/user/$(id -u)/rex/server.sock}"

      # Keep in sync with the rex-seat plugin in
      # modules/home/tui/ai-assistants/opencode/rex-seat.
      seat_dir="''${XDG_STATE_HOME:-$HOME/.local/state}/opencode/rex-seat"

      seat_debug() {
        if [ "''${REX_SEAT_DEBUG:-0}" = 1 ]; then
          echo "rexume: $*" >&2
        fi
      }

      resolve_seat() {
        [ -n "''${OPENCODE_SESSION_ID:-}" ] || return 0
        [ -d "$seat_dir" ] || return 0

        local claim pid block
        local -a claims=()
        for claim in "$seat_dir/$OPENCODE_SESSION_ID".*; do
          [ -f "$claim" ] || continue
          pid="''${claim##*.}"
          if [ ! -d "/proc/$pid" ]; then
            # The TUI that wrote this claim has exited. The absolute path
            # bypasses the agent shell's safe-rm shim, which would otherwise
            # move each stale claim into a graveyard.
            ${pkgs.coreutils}/bin/rm -f "$claim" 2>/dev/null || true
            continue
          fi
          read -r block <"$claim" || continue
          [ -n "''${block:-}" ] && claims+=("$block")
        done
        [ "''${#claims[@]}" -gt 0 ] || return 0

        local live
        if ! live="$(${config.programs.rex.package}/bin/rex --autostart=false --timeout 2s block ls --all -q --short=false 2>/dev/null)"; then
          seat_debug "could not read the Rex block list"
          return 0
        fi

        local -a candidates=()
        for block in "''${claims[@]}"; do
          case " ''${candidates[*]-} " in
            *" $block "*) continue ;;
          esac
          # Exact line match: the quiet listing is one full block id per line.
          case $'\n'"$live"$'\n' in
            *$'\n'"$block"$'\n'*) candidates+=("$block") ;;
          esac
        done

        case "''${#candidates[@]}" in
          0) return 0 ;;
          1)
            export REX_BLOCK="''${candidates[0]}"
            seat_debug "resolved session ''${OPENCODE_SESSION_ID} to $REX_BLOCK"
            ;;
          *)
            # The tool shell can carry the block of the pane that launched it;
            # when that block is one of the live claims it is not stale, so keep
            # it instead of refusing a session shown in two panes.
            if [ -n "''${REX_BLOCK:-}" ]; then
              case " ''${candidates[*]-} " in
                *" ''${REX_BLOCK} "*) return 0 ;;
              esac
            fi
            echo "rexume: ''${#candidates[@]} live Rex panes claim this session; run the command in the pane itself" >&2
            exit 1
            ;;
        esac
      }

      resolve_seat
      exec ${cfg.package}/bin/rexume "$@"
    '';

    # Mirrors the unit `rexume install` writes, so sd-switch owns the unit and
    # install is never needed. The daemon exits 0 when its executable is
    # replaced, which is why Restart covers every exit, and the start limit
    # stops a package that keeps failing.
    systemd.user.services.rexume = {
      Unit = {
        Description = "Rexume, which reopens agent conversations in restored Rex panes";
        StartLimitIntervalSec = 30;
        StartLimitBurst = 5;
      };
      Service = {
        ExecStart = "${cfg.package}/bin/rexume daemon --rex ${config.programs.rex.package}/bin/rex";
        Environment = [
          "PATH=${config.home.profileDirectory}/bin:/run/wrappers/bin:/run/current-system/sw/bin"
        ];
        Restart = "always";
        RestartSec = 2;
      };
      Install.WantedBy = ["default.target"];
    };

    # Reports outlive their workspace; prune the archived ones once a day. The
    # task store decides retention (archive time plus grace), never file age.
    systemd.user.services.rexume-reports-prune = {
      Unit.Description = "Prune reports of archived Rexume tasks";
      Service = {
        Type = "oneshot";
        ExecStart = "${rexumeReportsPrune}/bin/rexume-reports-prune ${cfg.package}/bin/rexume ${config.xdg.stateHome}/rexume/reports";
      };
    };
    systemd.user.timers.rexume-reports-prune = {
      Unit.Description = "Daily prune of archived Rexume task reports";
      Timer = {
        OnCalendar = "daily";
        Persistent = true;
      };
      Install.WantedBy = ["timers.target"];
    };

    # A TUI plugin: the shared OpenCode server also loads the auto-discovered
    # plugins/ directory, so this one is registered from cli.json instead. The
    # daemon rewrites only plugins/rexume/tui.ts, which is deliberately not
    # this path.
    xdg.configFile."opencode/rexume".source = "${cfg.package}/share/rexume/opencode";
  };
}
