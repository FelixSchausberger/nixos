{
  config,
  lib,
  inputs,
  ...
}: let
  # Filenames come from lib/wallpapers.nix so the dashboard background
  # (homepage.nix) resolves the same set without a second hardcoded list.
  inherit (inputs.self.lib) wallpapers;
in {
  options.wallpapers = {
    enable = lib.mkEnableOption "centralized wallpaper management" // {default = true;};

    defaultWallpaper = lib.mkOption {
      type = lib.types.str;
      inherit (wallpapers) default;
      defaultText = lib.literalExpression "inputs.self.lib.wallpapers.default";
      description = "Default wallpaper name";
      example = "solar-system";
    };

    available = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      default = wallpapers.available;
      defaultText = lib.literalExpression "inputs.self.lib.wallpapers.available";
      description = "Available wallpapers mapping name to filename";
    };

    availableBlurred = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      default = wallpapers.blurred;
      defaultText = lib.literalExpression "inputs.self.lib.wallpapers.blurred";
      description = "Available blurred wallpapers mapping name to filename";
    };

    wallpaperPath = lib.mkOption {
      type = lib.types.str;
      # The flake source is a store path, so every host resolves the same
      # immutable files; a checkout path would tie the session to one host's
      # installation directory and can change under a running awww.
      default = "${inputs.self}/modules/home/wallpapers";
      defaultText = lib.literalExpression ''"''${inputs.self}/modules/home/wallpapers"'';
      description = "Directory holding the bundled wallpapers";
    };

    poolRoot = lib.mkOption {
      type = lib.types.str;
      default = wallpapers.root;
      defaultText = lib.literalExpression "inputs.self.lib.wallpapers.root";
      description = ''
        Runtime pool of wallpaper folders, one directory per type. The awww
        rotation scans it recursively; a missing directory is normal on hosts
        that do not mount the pool and falls back to the bundled set.
      '';
    };

    publish = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = "${config.wallpapers.poolRoot}/${wallpapers.current}";
      defaultText = lib.literalExpression ''"''${config.wallpapers.poolRoot}/current.jpg"'';
      description = ''
        Stable JPEG copy of the selected wallpaper, for consumers outside the
        session such as the homepage dashboard, the media kiosk and COSMIC.
        Defaults to current.jpg in the pool root; set to null to disable
        publishing. The parent directory must already exist; the rotation
        never creates a mountpoint.
      '';
    };
  };

  config = let
    cfg = config.wallpapers;
    currentWallpaperFile = cfg.available.${cfg.defaultWallpaper};
    currentWallpaperPath = "${cfg.wallpaperPath}/${currentWallpaperFile}";
  in
    lib.mkIf cfg.enable {
      home = {
        # Export wallpaper information for other modules to use.
        sessionVariables = {
          DEFAULT_WALLPAPER = currentWallpaperPath;
          WALLPAPER_DIR = cfg.wallpaperPath;
        };

        shellAliases = {
          "wallpaper-list" = "find ${lib.escapeShellArg cfg.poolRoot} -type f 2>/dev/null | sort";
        };
      };

      # Seed the consumer copy with the Nix default so the homepage has an image
      # before the first rotation run. Never create the pool directory: while
      # the dataset is unmounted that would leave a shadow directory on the
      # root filesystem. The zz- prefix runs after writeBoundary and any earlier
      # home.file activation.
      home.activation.zz-wallpaper-current = lib.optionalString (cfg.publish != null) ''
        publish="${cfg.publish}"
        fallback="${currentWallpaperPath}"
        if [ ! -e "$publish" ] && [ -f "$fallback" ] && [ -d "$(dirname "$publish")" ]; then
          cp "$fallback" "$publish"
          chmod 0644 "$publish"
        fi
      '';
    };
}
