# Home modules for TUI-only hosts (WSL, headless, etc.)
{
  lib,
  inputs,
  ...
}: let
  inherit (inputs.self.lib) defaults;
in {
  imports = [
    ./shells
    ./tui
  ];

  # Basic home configuration
  home = {
    username = lib.mkDefault defaults.system.user;
    homeDirectory = lib.mkDefault defaults.paths.homeDir;

    # This value determines the Home Manager release that your
    # configuration is compatible with. This helps avoid breakage
    # when a new Home Manager release introduces backwards
    # incompatible changes.
    stateVersion = defaults.system.version;
  };
}
