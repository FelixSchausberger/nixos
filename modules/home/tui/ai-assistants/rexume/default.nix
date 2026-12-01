{
  config,
  inputs,
  lib,
  pkgs,
  ...
}: let
  cfg = config.tui.rexume;
  system = pkgs.stdenv.hostPlatform.system;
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
    home.file.".local/bin/rexume".source = pkgs.writeShellScript "rexume" ''
      export REX_SERVER="''${REX_SERVER:-unix:///run/user/$(id -u)/rex/server.sock}"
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

    # A TUI plugin: the shared OpenCode server also loads the auto-discovered
    # plugins/ directory, so this one is registered from cli.json instead. The
    # daemon rewrites only plugins/rexume/tui.ts, which is deliberately not
    # this path.
    xdg.configFile."opencode/rexume".source = "${cfg.package}/share/rexume/opencode";
  };
}
