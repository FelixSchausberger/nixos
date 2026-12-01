{
  config,
  lib,
  pkgs,
  ...
}: {
  home.packages = lib.mkIf (config.features.productivity.enable && lib.elem "notes" config.features.productivity.tools) (with pkgs; [
    obsidian
  ]);
}
