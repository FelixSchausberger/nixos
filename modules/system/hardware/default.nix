{
  imports = [
    ./audio.nix
    ./bluetooth.nix
    ./graphics.nix
    ./zfs.nix
    ./amd-gpu.nix
  ];

  hardware = {
    enableAllFirmware = true;
    # Better power management
    acpilight.enable = true;
  };
}
