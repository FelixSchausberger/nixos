{
  pkgs,
  lib,
  ...
}: {
  imports = [
    ../installer-shared.nix
    ../../modules/system/recovery-tools.nix
  ];

  hostConfig = {
    hostName = "installer";
    isGui = false;
    wms = [];
  };

  isoShared = {
    hostName = "installer";
    isoName = "nixos-installer-full.iso";
    volumeID = "NIXOS_FULL";
    extraPackages = with pkgs; [
      # Network diagnostics
      dnsutils
      inetutils
      whois

      # Installation tools
      nh
      screen
    ];
  };

  system.activationScripts.installerWelcome = import ../installer-welcome.nix {
    inherit lib;
    title = "NixOS Installation Environment (Full)";
    subtitle = "Complete recovery and installation tools";
    note = "This is the full ISO with GUI and comprehensive recovery tools.";
    hint = "lightweight testing, use installer-iso-minimal";
  };
}
