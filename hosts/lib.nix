# Host helper library: always-on baseline module sets and window manager
# module resolution.
let
  availableWMs = {
    cosmic = ../modules/system/wm/cosmic.nix;
    niri = ../modules/system/wm/niri.nix;
  };
  # Always-on modules every NixOS host gets. Only the hardware profile differs
  # by form factor: servers skip the desktop audio and graphics stack.
  common = [
    ../modules/system/core
    ../modules/system/hardware
    ../modules/system/network.nix
  ];
in {
  inherit common;
  desktop = common;
  laptop = common;
  server = [
    ../modules/system/core
    ../modules/system/hardware/server.nix
    ../modules/system/performance-profiles.nix
    ../modules/system/network.nix
  ];

  # Generate WM module imports from a list of window manager names.
  wmModules = wms:
    map (
      wm:
        if builtins.hasAttr wm availableWMs
        then availableWMs.${wm}
        else builtins.throw "Unknown window manager: ${wm}. Available: ${builtins.concatStringsSep ", " (builtins.attrNames availableWMs)}"
    )
    wms;
}
