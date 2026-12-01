# Flake entrypoint for the VMware variant of the HP ProBook host.
# importHost evaluates the disko config with the host: it carries the layout
# nixos-anywhere installs and the fileSystems the host mounts.
{lib, ...}: let
  importLib = import ../lib/import.nix {inherit lib;};
in {
  imports =
    importLib.importHost "hp-probook-vmware"
    ++ [
      ./hp-probook-vmware/hardware/hardware-configuration.nix
    ];
}
