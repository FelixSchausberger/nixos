# Flake entrypoint for the desktop host.
# importHost evaluates ./desktop/default.nix and ./desktop/disko.nix together:
# the disko config carries the ZFS layout nixos-anywhere installs and the
# fileSystems the host mounts, so it is not install-only.
{lib, ...}: let
  importLib = import ../lib/import.nix {inherit lib;};
in {
  imports =
    importLib.importHost "desktop"
    ++ [
      ./desktop/hardware/hardware-configuration.nix
    ];
}
