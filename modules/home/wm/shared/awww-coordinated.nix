# awww coordinated wallpaper daemon configuration
# Options-based module: enabled and configured via wm.awww options.
# graphical-session.target activates before WAYLAND_DISPLAY is set, causing
# awww-daemon to default to wayland-0 and fail to connect. Use a WM-specific
# session target (e.g. niri-session.target) instead.
#
# This module should be imported once. Configure via:
#   wm.awww.enable = true;
#   wm.awww.sessionTarget = "<wm>-session.target";
{
  lib,
  config,
  pkgs,
  ...
}: let
  cfg = config.wm.awww;
  inherit (config) wallpapers;

  # Bundled fallback for hosts that do not mount the pool and for the window
  # before the pool is mounted. The blur twins are hand-made for these files.
  fallbackNames = lib.attrNames wallpapers.available;
  fallbackCrisp = map (name: "${wallpapers.wallpaperPath}/${wallpapers.available.${name}}") fallbackNames;
  fallbackBlurred = map (name: "${wallpapers.wallpaperPath}/${wallpapers.availableBlurred.${name}}") fallbackNames;

  publishPath =
    if wallpapers.publish == null
    then ""
    else wallpapers.publish;

  rotate = pkgs.writeShellApplication {
    name = "awww-rotate-wallpaper";
    runtimeInputs = with pkgs; [
      awww
      imagemagick
      findutils
      coreutils
      util-linux
    ];
    text = ''
      transition="''${1:-fade}"
      case "$transition" in
        none|fade) ;;
        *)
          echo "unknown transition: $transition" >&2
          exit 2
          ;;
      esac

      pool=${lib.escapeShellArg wallpapers.poolRoot}
      publish=${lib.escapeShellArg publishPath}
      cache="''${XDG_CACHE_HOME:-$HOME/.cache}/awww-rotation"

      # One writer: the session init and the timer can fire together.
      mkdir -p "$cache"
      exec 9>"$cache/lock"
      flock -w 30 9 || exit 0

      # Runtime data: one directory per type, any depth. current.jpg and the
      # overview blur twins are not candidates.
      mapfile -t pool_files < <(
        find "$pool" -type f \
          \( -iname '*.jpg' -o -iname '*.jpeg' -o -iname '*.png' -o -iname '*.webp' \) \
          ! -iname 'current.jpg' ! -iname '*_blurred.*' ! -path '*/.*' \
          2>/dev/null | sort
      )

      fallback_crisp=(${lib.concatStringsSep " " (map lib.escapeShellArg fallbackCrisp)})
      fallback_blurred=(${lib.concatStringsSep " " (map lib.escapeShellArg fallbackBlurred)})

      blur=""
      if (( ''${#pool_files[@]} > 0 )); then
        file=$(printf '%s\n' "''${pool_files[@]}" | shuf -n 1)
      elif (( ''${#fallback_crisp[@]} > 0 )); then
        index=$((RANDOM % ''${#fallback_crisp[@]}))
        file="''${fallback_crisp[$index]}"
        blur="''${fallback_blurred[$index]}"
      else
        exit 0
      fi
      [[ -f "$file" ]] || exit 0
      echo "selected $file"

      # Consumers keep following the selection even when no session is up.
      # Never create the pool mountpoint: an unmounted dataset would leave a
      # shadow directory that hides current.jpg once the pool mounts.
      if [[ -n "$publish" && -d $(dirname "$publish") ]]; then
        temporary="$publish.tmp.$$"
        if magick "$file" -auto-orient -resize '3840x2160>' -strip -quality 92 "$temporary"; then
          mv -f "$temporary" "$publish"
          chmod 0644 "$publish"
        else
          rm -f "$temporary"
          echo "cannot publish $file" >&2
        fi
      fi

      # awww only paints into a live session with an output; the timer still
      # publishes while the host is headless.
      outputs=$(awww query 2>/dev/null) || exit 0
      [[ -n "$outputs" ]] || exit 0

      if [[ -z "$blur" ]]; then
        sibling="''${file%.*}_blurred.''${file##*.}"
        if [[ -f "$sibling" ]]; then
          blur="$sibling"
        else
          key=$(stat -c '%n:%s:%Y' "$file" | sha256sum | cut -c1-32)
          blur="$cache/blur/$key.jpg"
          if [[ ! -f "$blur" ]]; then
            mkdir -p "$cache/blur"
            if magick "$file" -auto-orient -resize 25% -blur 0x6 -resize 400% -strip -quality 88 "$blur.tmp.$$"; then
              mv -f "$blur.tmp.$$" "$blur"
            else
              rm -f "$blur.tmp.$$"
              echo "cannot blur $file" >&2
              blur=""
            fi
          fi
        fi
      fi

      if ! awww img "$file" --transition-type "$transition" --transition-duration 2; then
        echo "cannot apply $file" >&2
        exit 0
      fi
      if [[ -n "$blur" ]]; then
        awww img --namespace backdrop "$blur" --transition-type "$transition" --transition-duration 2 || true
      fi

      # One blurred JPEG per picked image would accumulate forever.
      find "$cache/blur" -type f -mtime +30 -delete 2>/dev/null || true
    '';
  };
in {
  options.wm.awww = {
    enable = lib.mkEnableOption "awww coordinated wallpaper daemon";

    sessionTarget = lib.mkOption {
      type = lib.types.str;
      description = "Systemd user target to bind awww services to";
      example = "niri-session.target";
    };
  };

  # awww serves the custom and wayle shells. Noctalia and dms render
  # their own wallpaper and overview backdrop surfaces.
  config = lib.mkIf (cfg.enable && !(builtins.elem (config.wm.shell or "custom") ["noctalia" "dms"])) {
    home.packages = [pkgs.awww];

    # Force a pick now instead of waiting for the timer.
    home.shellAliases."wallpaper-next" = "systemctl --user start awww-wallpaper-rotate.service";

    # awww daemon for workspace wallpapers (default namespace)
    systemd.user.services.awww-wallpaper = {
      Unit = {
        Description = "awww daemon for workspace wallpapers";
        After = [cfg.sessionTarget];
        PartOf = [cfg.sessionTarget];
        Wants = ["awww-wallpaper-init.service"];
      };
      Service = {
        Type = "simple";
        ExecStart = "${pkgs.awww}/bin/awww-daemon";
        Restart = "on-failure";
      };
      Install.WantedBy = [cfg.sessionTarget];
    };

    # awww daemon for blurred backdrop (backdrop namespace)
    systemd.user.services.awww-backdrop = {
      Unit = {
        Description = "awww daemon for Niri overview backdrop (blurred wallpapers)";
        After = [cfg.sessionTarget];
        PartOf = [cfg.sessionTarget];
      };
      Service = {
        Type = "simple";
        ExecStart = "${pkgs.awww}/bin/awww-daemon --namespace backdrop";
        Restart = "on-failure";
      };
      Install.WantedBy = [cfg.sessionTarget];
    };

    # Initialize both wallpapers on startup with a random pool image.
    systemd.user.services.awww-wallpaper-init = {
      Unit = {
        Description = "Set initial synchronized wallpapers";
        After = [
          "awww-wallpaper.service"
          "awww-backdrop.service"
        ];
        Requires = [
          "awww-wallpaper.service"
          "awww-backdrop.service"
        ];
      };
      Service = {
        Type = "oneshot";
        ExecStart = let
          initScript = pkgs.writeShellScript "awww-init" ''
            up() { ${pkgs.awww}/bin/awww query -n "$1" >/dev/null 2>&1; }

            # Wait (bounded) for both daemon sockets so a crashed daemon fails
            # the unit visibly instead of spinning forever in `activating`.
            for i in $(seq 1 100); do
              if up; then break; fi
              ${pkgs.coreutils}/bin/sleep 0.1
            done
            if ! up; then
              echo "awww daemon (default namespace) unreachable after 10s" >&2
              exit 1
            fi

            for i in $(seq 1 100); do
              if up backdrop; then break; fi
              ${pkgs.coreutils}/bin/sleep 0.1
            done
            if ! up backdrop; then
              echo "awww daemon (backdrop namespace) unreachable after 10s" >&2
              exit 1
            fi

            # Skip initialization when the daemon has no active outputs yet
            # (for example, virtual/headless-only startup).
            if [ -z "$(${pkgs.awww}/bin/awww query 2>/dev/null)" ]; then
              exit 0
            fi

            exec ${rotate}/bin/awww-rotate-wallpaper none
          '';
        in
          initScript;
      };
    };

    # Rotate both wallpapers together (30 min schedule).
    systemd.user.timers.awww-wallpaper-rotate = {
      Unit = {
        Description = "Timer for rotating synchronized wallpapers";
      };
      Timer = {
        # Run shortly after session start to handle late-appearing outputs
        # (e.g. DP monitors that come up after compositor initialization).
        OnActiveSec = "20s";
        OnUnitActiveSec = "30m";
        Unit = "awww-wallpaper-rotate.service";
      };
      Install.WantedBy = ["timers.target"];
    };

    systemd.user.services.awww-wallpaper-rotate = {
      Unit = {
        Description = "Rotate synchronized wallpapers";
      };
      Service = {
        Type = "oneshot";
        ExecStart = "${rotate}/bin/awww-rotate-wallpaper fade";
      };
    };
  };
}
