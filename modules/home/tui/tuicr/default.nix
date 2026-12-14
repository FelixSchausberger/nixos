{
  config,
  inputs,
  lib,
  pkgs,
  ...
}: let
  # nixpkgs' tuicr is 0.30.0; the pin in pkgs/tuicr carries 0.31.0, whose
  # change-id anchoring keeps review comments across a worker's amend.
  tuicr = inputs.self.packages.${pkgs.stdenv.hostPlatform.system}.tuicr;
in {
  options.tui.tuicr = {
    enable =
      lib.mkEnableOption "tuicr code review TUI"
      // {
        default = true;
      };
  };

  config = lib.mkIf config.tui.tuicr.enable {
    home.packages = [tuicr];

    # tuicr bundles catppuccin-mocha, so the theme matches the fleet without a
    # generated palette; unlike TTT it ships the palette itself. `editor` is
    # deliberately unset: tuicr's built-in default is a literal `nvim`, which
    # would bypass the fleet's $EDITOR policy (nvedit in editors/default.nix);
    # unset inherits that variable instead. comment_vim restores modal editing
    # in the review comment box.
    xdg.configFile."tuicr/config.toml".text = ''
      theme = "catppuccin-mocha"
      comment_vim = true
      comment_types = [
        { id = "note", label = "note", definition = "walkthrough annotation", color = "blue" }
      ]
    '';
  };
}
