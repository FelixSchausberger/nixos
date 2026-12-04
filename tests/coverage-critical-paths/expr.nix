# Test: host evaluation and critical invariants for the deployed hosts.
#
# The snapshot pins the per-host values that legitimately differ (firewall
# ports, groups, service enablement) so drift stays visible. The assertions
# below cover the invariants that must hold on every host; a violation fails
# this check with the host and the reason instead of silently entering the
# snapshot as another `false`.
{flake, ...}: let
  lib = flake.inputs.nixpkgs.lib;
  configs = flake.nixosConfigurations;

  # WSL boots /nix/var/nix/profiles/system directly, so it has no bootloader;
  # every physical host must have one.
  isWsl = hostName: hostName == "hp-probook-wsl";

  getCriticalPaths = hostName: config: let
    users = config.users.users;
    mainUser = users.schausberger or {};
    services = config.systemd.services;
    loader = config.boot.loader.systemd-boot.enable or config.boot.loader.grub.enable or false;
    sudoEnabled =
      (config.security.sudo.enable or false)
      || (config.security.sudo-rs.enable or false);

    violations =
      lib.optional (config.networking.hostName != hostName)
      "networking.hostName does not match the host key"
      ++ lib.optional (!config.networking.firewall.enable)
      "the firewall is disabled"
      ++ lib.optional (!(builtins.hasAttr "schausberger" users))
      "the main user is missing"
      ++ lib.optional (!(builtins.elem "wheel" (mainUser.extraGroups or [])))
      "the main user is not in wheel"
      ++ lib.optional config.users.mutableUsers
      "mutableUsers is on"
      ++ lib.optional (!sudoEnabled)
      "neither sudo nor sudo-rs is enabled"
      ++ lib.optional (!(builtins.hasAttr "sudo" config.security.pam.services))
      "the sudo PAM service is missing"
      ++ lib.optional (!(builtins.hasAttr "home-manager-schausberger" services))
      "the home-manager service is missing"
      ++ lib.optional (!(builtins.hasAttr "dbus" services))
      "the dbus service is missing"
      ++ lib.optional (!(isWsl hostName) && !loader)
      "a physical host has no bootloader"
      ++ lib.optional (isWsl hostName && loader)
      "WSL must not have a bootloader";
  in
    if violations != []
    then throw "coverage-critical-paths: ${hostName}: ${lib.concatStringsSep "; " violations}"
    else {
      inherit hostName;

      boot = {
        inherit loader;
        kernel_is_linux = builtins.match "linux.*" (config.boot.kernelPackages.kernel.name or "") != null;
      };

      networking = {
        inherit (config.networking) hostName;
        networkmanager_enabled = config.networking.networkmanager.enable or false;
        firewall_enabled = config.networking.firewall.enable;
        firewall_allowed_tcp = config.networking.firewall.allowedTCPPorts or [];
        nameservers = config.networking.nameservers or [];
      };

      users = {
        main_user_exists = builtins.hasAttr "schausberger" users;
        main_user_groups = mainUser.extraGroups or [];
        mutable_users = config.users.mutableUsers;
      };

      security = {
        sudo_rs_enabled = config.security.sudo-rs.enable or false;
        polkit_enabled = config.security.polkit.enable;
        rtkit_enabled = config.security.rtkit.enable;
        has_pam_sudo = builtins.hasAttr "sudo" config.security.pam.services;
      };

      systemd_services = {
        networkmanager = services ? NetworkManager;
        dbus = builtins.hasAttr "dbus" services;
        systemd_timesyncd = builtins.hasAttr "systemd-timesyncd" services;
        home_manager = builtins.hasAttr "home-manager-schausberger" services;
      };
    };
in {
  # Deployed hosts only. Shelf configs in flake.legacyConfigurations are
  # opt-in and intentionally not evaluated by CI.
  desktop = getCriticalPaths "desktop" configs.desktop.config;
  hp-probook-wsl = getCriticalPaths "hp-probook-wsl" configs.hp-probook-wsl.config;
  m920q = getCriticalPaths "m920q" configs.m920q.config;
  surface = getCriticalPaths "surface" configs.surface.config;
}
