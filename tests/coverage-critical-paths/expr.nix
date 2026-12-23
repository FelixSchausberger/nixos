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

  # Boot dependency contract for the ZFS hosts: the initrd imports only the
  # root pool, and every auxiliary pool is storage, not a boot prerequisite. A
  # pool in boot.zfs.extraPools becomes a dependency of zfs-import.target, and
  # a ZFS filesystem without noauto becomes a mount required by
  # local-fs.target; either one turns a missing or corrupt backup disk into an
  # emergency boot. Nested automounts fail at runtime because a child automount
  # starts the parent mount, which then makes the parent automount refuse with
  # "path is already a mount point". Every ZFS entry needs zfsutil because
  # OpenZFS >= 2.4 refuses mount(8) on native (non-legacy) mountpoints without
  # it; disko adds it to its generated entries, hand-written fileSystems
  # entries must declare it.
  zfsBootViolations = config: let
    poolOf = fs: lib.head (lib.splitString "/" fs.device);
    root = config.fileSystems."/" or null;
    rootPool =
      if root != null && (root.fsType or "") == "zfs"
      then poolOf root
      else null;
    zfsFileSystems =
      lib.filterAttrs (_: fs: (fs.fsType or "") == "zfs") config.fileSystems;
    extraPools = config.boot.zfs.extraPools or [];
    auxPools = lib.unique (
      lib.filter (pool: pool != rootPool) (
        map poolOf (lib.attrValues zfsFileSystems) ++ extraPools
      )
    );
    auxExtraPools = lib.filter (pool: pool != rootPool) extraPools;
    auxMounts = lib.filterAttrs (_: fs: lib.elem (poolOf fs) auxPools) zfsFileSystems;
    auxWithoutNoauto =
      lib.attrNames (lib.filterAttrs (_: fs: !(lib.elem "noauto" (fs.options or []))) auxMounts);
    automounts = lib.attrNames (
      lib.filterAttrs (_: fs: lib.elem "x-systemd.automount" (fs.options or [])) zfsFileSystems
    );
    zfsWithoutZfsutil = lib.attrNames (
      lib.filterAttrs (_: fs: !(lib.elem "zfsutil" (fs.options or []))) zfsFileSystems
    );
    nestedAutomounts =
      lib.filter (
        mountPoint: lib.any (parent: parent != mountPoint && lib.hasPrefix "${parent}/" mountPoint) automounts
      )
      automounts;
    auxInImportTarget =
      lib.filter (
        pool: lib.elem "zfs-import.target" (config.systemd.services."zfs-import-${pool}".requiredBy or [])
      )
      auxPools;
  in
    lib.optional (auxExtraPools != [])
    "boot.zfs.extraPools makes auxiliary pool(s) boot-critical: ${lib.concatStringsSep ", " auxExtraPools}"
    ++ lib.optional (auxWithoutNoauto != [])
    "auxiliary ZFS mounts lack noauto: ${lib.concatStringsSep ", " auxWithoutNoauto}"
    ++ lib.optional (nestedAutomounts != [])
    "nested ZFS automounts: ${lib.concatStringsSep ", " nestedAutomounts}"
    ++ lib.optional (zfsWithoutZfsutil != [])
    "ZFS mounts lack zfsutil: ${lib.concatStringsSep ", " zfsWithoutZfsutil}"
    ++ lib.optional (auxInImportTarget != [])
    "zfs-import.target requires auxiliary pool(s): ${lib.concatStringsSep ", " auxInImportTarget}";

  # Syncoid replica targets must be prune-only: sanoid creating its own
  # autosnap_* snapshot on a target collides with the source snapshot of the
  # same name (different GUID), which makes `zfs receive -F` fail with
  # "destination already exists". Every target therefore needs a
  # sanoidDatasets entry with autosnap = false while backup is enabled.
  replicaPolicyViolations = config: let
    backup = config.modules.system.homelab.backup;
    check = name: let
      target = backup.syncoidCommands.${name}.target;
    in
      lib.optional (!builtins.hasAttr target backup.sanoidDatasets)
      "syncoid command '${name}' targets '${target}' without a sanoidDatasets entry"
      ++ lib.optional (
        builtins.hasAttr target backup.sanoidDatasets
        && (backup.sanoidDatasets.${target}.autosnap or null) != false
      )
      "syncoid target '${target}' (command '${name}') does not set autosnap = false";
  in
    lib.optionals backup.enable (
      lib.unique (lib.concatMap check (lib.attrNames backup.syncoidCommands))
    );

  getCriticalPaths = hostName: config: let
    users = config.users.users;
    mainUser = users.schausberger or {};
    services = config.systemd.services;
    loader = config.boot.loader.systemd-boot.enable or config.boot.loader.grub.enable or false;
    sudoEnabled =
      (config.security.sudo.enable or false)
      || (config.security.sudo-rs.enable or false);

    violations =
      zfsBootViolations config
      ++ replicaPolicyViolations config
      ++ lib.optional (config.networking.hostName != hostName)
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
