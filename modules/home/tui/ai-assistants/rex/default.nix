{
  config,
  inputs,
  lib,
  pkgs,
  ...
}: let
  cfg = config.tui.rex;
  enabled = cfg.enable || cfg.server.enable;
  system = pkgs.stdenv.hostPlatform.system;
  plannotator = inputs.self.packages.${system}.plannotator-tui;
  # The Rex Annotate module is vendored (pkgs/plannotator-tui/annotate.nix)
  # instead of generated: upstream 0.21.1 hands Rex a raw block id in the
  # session position, where only a namespaced full block ID resolves. The
  # derivation substitutes the pinned binary, and `plannotator-tui rex install`
  # is never run into this path, so the patched module cannot be overwritten.
  annotateModule = pkgs.callPackage ../../../../../pkgs/plannotator-tui/annotate.nix {
    plannotator-tui = plannotator;
  };
in {
  imports = [inputs.rex.homeManagerModules.default];

  options.tui.rex = {
    enable = lib.mkEnableOption "Rex client";

    server.enable = lib.mkEnableOption "Rex personal server as a systemd user service";

    windowsClient.enable = lib.mkEnableOption "deploy the Rex config and appearance settings to the Windows client";
  };

  config = lib.mkMerge [
    (lib.mkIf enabled {
      programs.rex = {
        enable = true;

        # The server owns the keymap so every client sees the same bindings.
        # Changes apply with `rex config reload`.
        config = ./init.lua;

        # modules/home/tui/git.nix includes the packaged guard in the
        # lazyssh-managed ~/.ssh/config, because programs.ssh stays off here.
        sshGuard = false;
      };

      # SSH non-interactive commands check ~/.local/bin explicitly; the home
      # profile is not guaranteed to be on that PATH.
      home.file.".local/bin/rex".source = "${config.programs.rex.package}/bin/rex";

      # rdxt's palette actions load from init.lua with pcall; the link puts
      # the plugin beside the config, and the Windows bundled server silently
      # skips it when the plugin directory is absent.
      home.file.".config/rex/plugins/rdxt/init.lua".source = "${inputs.self.packages.${system}.rex-doc}/share/rex-doc/plugin.lua";

      # rex-obsidian loads from the same relative path as an upstream git
      # clone; the Windows bundled server has no link and skips it.
      home.file.".config/rex/rex-obsidian".source = "${inputs.self.packages.${system}.rex-obsidian}/share/rex-obsidian";

      # rdxt renders Markdown in-process; no external renderer is installed.
      home.packages = [inputs.self.packages.${system}.rex-doc plannotator];

      # The Annotate actions load this module from init.lua with keys off; the
      # package's binary is on PATH for the plan review and annotation launchers.
      xdg.configFile."rex/plannotator/annotate.lua".source = annotateModule;

      # Rex installs the skill for OpenCode (no hook is available for it yet).
      # The activation is idempotent and keeps the skill in step with Rex.
      home.activation.rexSkillSetup = lib.hm.dag.entryAfter ["writeBoundary"] ''
        if [ -z "''${DRY_RUN_CMD:-}" ]; then
          ${config.programs.rex.package}/bin/rex skill setup --agent opencode >/dev/null 2>&1 \
            || echo "rex: skill setup for OpenCode failed" >&2
        fi
      '';
    })

    (lib.mkIf cfg.server.enable {
      services.rex = {
        enable = true;

        # The service runs as this account, so sessions keep the user's files
        # and jj workspaces. The login shell sets PATH for each terminal; this
        # covers server-side helpers.
        environment.PATH = "${config.home.homeDirectory}/.local/bin:/run/wrappers/bin:${config.home.homeDirectory}/.nix-profile/bin:${config.home.profileDirectory}/bin:/nix/var/nix/profiles/default/bin:/run/current-system/sw/bin";
      };
    })

    # Rex for Windows runs every action from its own bundled server's
    # configuration file, so the m920q server's init.lua does not reach the
    # Windows keymap. Deploy the same file to %AppData%\rex\init.lua through
    # the /mnt/c mount, with the same writable-profile guard as WezTerm.
    # The local settings file holds user-local UI state and marks itself as
    # not hand-editable; patch only the managed appearance keys so keybinds,
    # shells, font weight/features and other local settings survive.
    (lib.mkIf cfg.windowsClient.enable {
      home.file.".config/rex/windows-init.lua".source = ./init.lua;
      home.file.".config/rex/windows-plannotator-annotate.lua".source = annotateModule;

      home.activation.zz-rex-windows-deploy = lib.hm.dag.entryAfter ["writeBoundary"] ''
        for winhome in /mnt/c/Users/*/AppData; do
          [ -d "$winhome" ] || continue
          winuser="$(basename "$(dirname "$winhome")")"
          [ -w "/mnt/c/Users/$winuser" ] || continue
          [ -f "$HOME/.config/rex/windows-init.lua" ] || continue
          [ -f "$HOME/.config/rex/windows-plannotator-annotate.lua" ] || continue
          target="/mnt/c/Users/$winuser/AppData/Roaming/rex"
          mkdir -p "$target/plannotator"
          chmod u+w "$target/init.lua" "$target/plannotator/annotate.lua" 2>/dev/null || true
          cp "$HOME/.config/rex/windows-init.lua" "$target/init.lua"
          cp "$HOME/.config/rex/windows-plannotator-annotate.lua" "$target/plannotator/annotate.lua"
          chmod 0644 "$target/init.lua" "$target/plannotator/annotate.lua"

          # config.ini is user-local Windows state; seed from the bundled
          # template only when absent, then patch only the managed keys.
          rexlocal="/mnt/c/Users/$winuser/AppData/Local/Superlogical/Rex"
          if [ -d "$rexlocal" ]; then
            if [ ! -f "$rexlocal/config.ini" ] && [ -f "$rexlocal/default_config.ini" ]; then
              cp "$rexlocal/default_config.ini" "$rexlocal/config.ini"
            fi
            if [ -f "$rexlocal/config.ini" ]; then
              ${pkgs.python3}/bin/python3 ${./update-windows-config.py} "$rexlocal/config.ini"
            fi
          fi
        done
      '';
    })
  ];
}
