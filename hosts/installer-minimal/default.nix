{
  lib,
  pkgs,
  inputs,
  ...
}: let
  # nixos-wizard references pkgs.nixfmt-classic in its postInstall, which was
  # removed from nixpkgs and now throws. Patch the derivation to skip that.
  nixos-wizard-patched = import ../../lib/nixos-wizard.nix {inherit pkgs inputs;};
in {
  imports = [
    ../installer-shared.nix
  ];

  hostConfig = {
    hostName = "installer-minimal";
    isGui = false;
    wms = [];
  };

  isoShared = {
    hostName = "installer-minimal";
    isoName = "nixos-installer-minimal.iso";
    volumeID = "NIXOS_MIN";
    autoLoginUser = true;
    extraPackages = [
      nixos-wizard-patched
    ];
  };

  # Override schausberger user for ISO (empty password, no sops)
  users.users.schausberger = {
    hashedPasswordFile = lib.mkForce null;
    password = ""; # Empty password for easy ISO login
  };

  system.activationScripts.installerWelcome = import ../installer-welcome.nix {
    inherit lib;
    title = "NixOS Minimal Installation Environment";
    subtitle = "Fast, lightweight installer for testing";
    note = "This is the minimal ISO - essential tools only.";
    hint = "full recovery environment, use installer-iso-full";
  };
}
