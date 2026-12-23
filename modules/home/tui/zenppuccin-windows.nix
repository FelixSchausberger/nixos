{
  config,
  inputs,
  lib,
  pkgs,
  ...
}: let
  cfg = config.tui.windows-zenppuccin;
  zenppuccin = import ../../../lib/zenppuccin.nix;

  # Home Manager stages the source files and generated lines under
  # ~/.config/zenppuccin/windows for the activation helper to read across the
  # /mnt/c mount. Home Manager only creates symlinks for these paths; the
  # helper copies the theme into each Windows profile as real files.
  stageRoot = ".config/zenppuccin/windows";

  # The profile prefs plus the stylesheet gate the theme imports require.
  # prefs.js is never written; the helper keeps these in a managed user.js
  # block so Zen reads them on its next start.
  prefs =
    zenppuccin.prefs
    // {
      "toolkit.legacyUserProfileCustomizations.stylesheets" = true;
    };

  prefValue = value:
    if builtins.isBool value
    then
      (
        if value
        then "true"
        else "false"
      )
    else builtins.toJSON value;

  prefLines =
    lib.concatMapStringsSep "\n" (
      name: let
        value = prefs.${name};
      in ''user_pref(${builtins.toJSON name}, ${prefValue value});''
    ) (builtins.attrNames prefs)
    + "\n";

  themeFiles = lib.listToAttrs (map (rel:
      lib.nameValuePair "${stageRoot}/theme/${rel}" {
        source = inputs.zenppuccin + "/${rel}";
      })
    zenppuccin.cssFiles);
in {
  options.tui.windows-zenppuccin = {
    enable = lib.mkEnableOption "Zenppuccin theme deployment to Windows Zen Browser profiles";
  };

  config = lib.mkIf cfg.enable {
    home.file =
      themeFiles
      // {
        "${stageRoot}/userChrome.import".text = zenppuccin.imports.userChrome + "\n";
        "${stageRoot}/userContent.import".text = zenppuccin.imports.userContent + "\n";
        "${stageRoot}/user.prefs.js".text = prefLines;
      };

    # Deploy to every accessible Windows account that already has a Zen data
    # directory, mirroring the WezTerm/Windows Terminal Windows deploys.
    # Off-Windows hosts match nothing.
    home.activation.zz-zenppuccin-windows-deploy = lib.hm.dag.entryAfter ["writeBoundary"] ''
      zenppuccin_stage="$HOME/.config/zenppuccin/windows"
      if [ -d "$zenppuccin_stage" ]; then
        for winhome in /mnt/c/Users/*/AppData; do
          [ -d "$winhome" ] || continue
          winuser="$(basename "$(dirname "$winhome")")"
          [ -w "/mnt/c/Users/$winuser" ] || continue
          zenroot="$winhome/Roaming/zen"
          [ -d "$zenroot" ] || continue
          ${pkgs.python3}/bin/python3 ${./zenppuccin-windows-deploy.py} "$zenppuccin_stage" "$zenroot"
        done
      fi
    '';
  };
}
