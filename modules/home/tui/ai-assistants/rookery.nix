{
  config,
  inputs,
  ...
}: {
  imports = [inputs.rookery.homeManagerModules.default];

  programs.rookery = {
    enable = true;
    # Keep the existing shared workspace base; the module default would pick
    # a writable parent of cwd at runtime.
    base = "${config.home.homeDirectory}/.local/share/ocws";
    # The board/GC surfaces stay off; the OpenCode plugin and CLI cover seats.
    tui.enable = false;
    gc.enable = false;
  };
}
