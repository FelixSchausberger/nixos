# dufs HTTPS/WebDAV frontend for the live data share. Nextcloud stays enabled
# as the current DAV backend until its retirement; dufs is the lightweight
# file/WebDAV front bound to loopback behind Caddy's public host vhost. dufs
# has no LOCK/UNLOCK support, so WebDAV clients that require locking are
# unsupported; the Obsidian vault stays on Syncthing.
#
# A second dedicated instance (dufs-seedvault) serves only the writable
# /per/mnt/data/backups/seedvault directory for GrapheneOS Seedvault's WebDAV
# transport, which uses OPTIONS, PROPFIND, MKCOL, PUT, GET, HEAD, DELETE and
# MOVE and needs no locks. It writes under <base URL>/.SeedVaultAndroidBackup/;
# the main dufs instance keeps /backups read-only.
#
# Access control is layered so nothing depends on `hidden` (which only omits
# names from directory listings):
# - the service runs as the dedicated `dufs` user with primary group
#   `sambashare`, so 0700 private and service directories stay unreadable
#   while the existing group ACLs on /per/mnt/data keep working;
# - /per/mnt/data/.zfs is masked in the unit's mount namespace, because ZFS
#   snapshots are 0777 root:root and otherwise reachable by direct path even
#   with snapdir=hidden;
# - the read-only paths are denied writes both in DUFS_AUTH and in the
#   unit's mount namespace.
{
  config,
  inputs,
  lib,
  pkgs,
  ...
}: let
  cfg = config.modules.system.homelab.dufs;
  inherit (inputs.self.lib) defaults;

  # Read-only over WebDAV: the notes vault is written by Syncthing only,
  # backups collects device/service dumps and the vaultwarden DR folder is
  # written by its generator. dufs must never mutate them.
  readOnlyPaths = [
    "${cfg.dataPath}/notes"
    "${cfg.dataPath}/backups"
    "${cfg.dataPath}/services/vaultwarden-dr"
  ];

  # Writable dufs instance for Seedvault phone backups. The YAML config carries
  # no credentials; DUFS_AUTH arrives through the sops-rendered EnvironmentFile.
  seedvaultConfig = (pkgs.formats.yaml {}).generate "dufs-seedvault.yaml" {
    bind = [cfg.seedvault.host];
    port = cfg.seedvault.port;
    "serve-path" = cfg.seedvault.path;
    "allow-upload" = true;
    "allow-delete" = true;
    "allow-search" = true;
    "allow-archive" = true;
  };
in {
  options.modules.system.homelab.dufs = {
    enable = lib.mkEnableOption "dufs HTTPS/WebDAV access to the homelab data share";

    dataPath = lib.mkOption {
      type = lib.types.str;
      default = "/per/mnt/data";
      description = "Root directory of the shared data tree served by dufs";
    };

    port = lib.mkOption {
      type = lib.types.port;
      default = inputs.self.lib.homelabPorts.dufs;
      description = "Loopback HTTP port for dufs (Caddy terminates TLS)";
    };

    host = lib.mkOption {
      type = lib.types.str;
      default = "127.0.0.1";
      description = "Bind address for dufs; loopback only, Caddy is the front";
    };

    seedvault = {
      enable = lib.mkEnableOption "dedicated writable dufs WebDAV endpoint for GrapheneOS Seedvault";

      path = lib.mkOption {
        type = lib.types.str;
        default = "/per/mnt/data/backups/seedvault";
        description = "Dedicated writable directory served as the Seedvault WebDAV root";
      };

      port = lib.mkOption {
        type = lib.types.port;
        default = inputs.self.lib.homelabPorts.seedvault;
        description = "Loopback HTTP port for dufs-seedvault (Caddy terminates TLS)";
      };

      host = lib.mkOption {
        type = lib.types.str;
        default = "127.0.0.1";
        description = "Bind address for dufs-seedvault; loopback only, Caddy is the front";
      };
    };
  };

  config = lib.mkMerge [
    (lib.mkIf cfg.enable {
      # Shared data-share group for the existing ACL consumers (calibre-web,
      # syncthing-vault, backups, archive, vaultwarden DR, Nextcloud). The main
      # user keeps membership for group ACL access and the dufs service user
      # gets it as its primary group so ACLs apply without a supplementary group.
      users.groups.sambashare = {};
      users.users.${defaults.system.user}.extraGroups = ["sambashare"];
      users.users.dufs = {
        isSystemUser = true;
        group = "sambashare";
      };

      systemd.tmpfiles.rules = [
        "d ${cfg.dataPath} 0775 root sambashare -"
        # Allow sambashare group full access + default ACL for new files
        "a+ ${cfg.dataPath} - - - - g:sambashare:rwx,d:g:sambashare:rwx"
        # Obsidian vault and Documents (Nextcloud-exposed dirs). The vault is
        # Nextcloud's external-storage target, so the sambashare group gets
        # read-only access; dufs marks /notes read-only as well (writes through
        # WebDAV would bypass the Nextcloud etag machinery and surface as a
        # blocked client sync later).
        "a+ ${cfg.dataPath}/notes - - - - g:sambashare:rx,d:g:sambashare:rx"
        "a+ ${cfg.dataPath}/documents - - - - g:sambashare:rwx,d:g:sambashare:rwx"
        # projects root: own group gets full access, nextcloud only traverse
        # (x) so the projects/cad mount is reachable without exposing sibling
        # project dirs. projects/cad and inbox are nextcloud external-storage
        # mounts: default ACL keeps nextcloud-created files accessible to the
        # sambashare group (dufs/calibre-web/archive).
        "d ${cfg.dataPath}/inbox 0775 schausberger users -"
        "a+ ${cfg.dataPath}/projects - - - - g:sambashare:rwx,d:g:sambashare:rwx,u:nextcloud:x,d:u:nextcloud:x"
        "a+ ${cfg.dataPath}/projects/cad - - - - g:sambashare:rwx,d:g:sambashare:rwx"
        "a+ ${cfg.dataPath}/inbox - - - - g:sambashare:rwx,d:g:sambashare:rwx"
        # backups is dufs-read-only and collects device and service dumps, so
        # it stays closed to other local users while the share group keeps
        # access. The default ACL closes children created outside dufs (an
        # agent's umask would otherwise make them 0755).
        "d ${cfg.dataPath}/backups 0750 ${defaults.system.user} sambashare -"
        "a+ ${cfg.dataPath}/backups - - - - d:u::rwx,d:g::rwx,d:o::---"
      ];

      # The password lives in sops; the template renders DUFS_AUTH for the
      # service's EnvironmentFile. A plain value must avoid the rule delimiters
      # (@, :, ,, |) or be a sha-512 crypt hash ($6$...) so it cannot break the
      # auth rule parsing.
      sops.secrets."dufs/password" = {};
      sops.templates."dufs/env" = {
        content = ''
          DUFS_AUTH=schausberger:${config.sops.placeholder."dufs/password"}@/:rw,/notes:ro,/backups:ro,/services/vaultwarden-dr:ro
        '';
        owner = "dufs";
        path = "/run/secrets/dufs/env";
        mode = "0400";
        # systemd reads EnvironmentFile only at unit start, so sops-nix restarts
        # the service when a rotated credential changes the rendered file.
        restartUnits = ["dufs.service"];
      };

      services.dufs = {
        enable = true;
        user = "dufs";
        group = "sambashare";
        servePath = cfg.dataPath;
        bindAddresses = [cfg.host];
        inherit (cfg) port;
        openFirewall = false;
        environmentFile = config.sops.templates."dufs/env".path;
        settings = {
          allow-upload = true;
          allow-delete = true;
          allow-search = true;
          allow-archive = true;
          # Cosmetic listing suppression only; access control is the separate
          # user and the unit's InaccessiblePaths/ReadOnlyPaths masks below.
          hidden = [".zfs" "private"];
        };
      };

      systemd.services.dufs = {
        # Resolve the /per/mnt/data automount before the unit's mount namespace
        # is built: binding the untriggered mount point would hide the real
        # dataset behind an empty directory.
        unitConfig.RequiresMountsFor = [cfg.dataPath];
        serviceConfig = {
          # The module's 0077 umask would make uploads unreadable to group
          # members (Nextcloud/Syncthing share the tree via sambashare); 0002
          # keeps new files group-writable.
          UMask = lib.mkForce "0002";
          # Mask root-visible ZFS snapshots out of the service namespace.
          InaccessiblePaths = ["${cfg.dataPath}/.zfs"];
          # Kernel-enforce the read-only paths even if a DUFS_AUTH rule is
          # misconfigured; these are nested inside the module's ReadWritePaths
          # and are applied after it, so the more specific read-only bind wins.
          ReadOnlyPaths = readOnlyPaths;
        };
      };
    })

    (lib.mkIf cfg.seedvault.enable {
      assertions = [
        {
          assertion = cfg.enable;
          message = "modules.system.homelab.dufs.seedvault requires modules.system.homelab.dufs.enable (the Seedvault endpoint shares the dufs service user and sambashare group)";
        }
      ];

      # Dedicated writable directory for Seedvault. Files are group-shared so
      # the human and backup pipeline can read what dufs writes; the parent
      # /backups rules stay untouched. The default ACL keeps children
      # group-writable and closed to other local users.
      systemd.tmpfiles.rules = [
        "d ${cfg.seedvault.path} 0775 dufs sambashare -"
        "a+ ${cfg.seedvault.path} - - - - g:sambashare:rwx,d:g:sambashare:rwx"
      ];

      # The password lives in sops; the template renders DUFS_AUTH for the
      # service's EnvironmentFile. A plain value must avoid the rule
      # delimiters (@, :, ,, |) or be a sha-512 crypt hash ($6$...) so it
      # cannot break the auth rule parsing. The human adds the secret to sops
      # before deploy.
      sops.secrets."dufs/seedvault-password" = {};
      sops.templates."dufs-seedvault/env" = {
        content = ''
          DUFS_AUTH=seedvault:${config.sops.placeholder."dufs/seedvault-password"}@/:rw
        '';
        owner = "dufs";
        path = "/run/secrets/dufs-seedvault/env";
        mode = "0400";
        # systemd reads EnvironmentFile only at unit start, so sops-nix
        # restarts the service when a rotated credential changes the rendered
        # file.
        restartUnits = ["dufs-seedvault.service"];
      };

      # Writable Seedvault WebDAV endpoint. Only the dedicated backup
      # directory is reachable and writable; ProtectSystem=strict leaves the
      # rest of the filesystem read-only, and the auth rule grants rw only on
      # the served root.
      #
      # Human steps:
      # 1. Add dufs/seedvault-password to secrets/secrets.yaml with sops (a
      #    plain value without @ : , | delimiters, or a $6$ sha-512 crypt
      #    hash) and commit the encrypted file.
      # 2. Deploy m920q; verify dufs-seedvault.service is active and
      #    https://seedvault.schausberger.dev/ responds with an auth
      #    challenge.
      # 3. On the phone: Settings > System > Backup > Backup location >
      #    WebDAV Cloud, URL https://seedvault.schausberger.dev/, username
      #    seedvault, password from sops.
      # 4. Run a fresh backup and confirm .SeedVaultAndroidBackup lands under
      #    /per/mnt/data/backups/seedvault; only then retire Nextcloud.
      systemd.services.dufs-seedvault = {
        description = "Writable dufs Seedvault WebDAV endpoint";
        after = ["network.target"];
        wantedBy = ["multi-user.target"];
        # Resolve the /per/mnt/data automount before the unit's mount namespace
        # is built: binding the untriggered mount point would hide the real
        # dataset behind an empty directory.
        unitConfig.RequiresMountsFor = [cfg.dataPath];
        serviceConfig = {
          User = "dufs";
          Group = "sambashare";
          ExecStart = "${lib.getExe pkgs.dufs} --config ${seedvaultConfig}";
          EnvironmentFile = [config.sops.templates."dufs-seedvault/env".path];
          Restart = "on-failure";
          # Group-writable uploads keep sambashare sharing working; the
          # default ACL keeps new files closed to other local users.
          UMask = "0002";
          # Mask root-visible ZFS snapshots out of the service namespace.
          InaccessiblePaths = ["${cfg.dataPath}/.zfs"];
          # The only writable path is the dedicated Seedvault directory; the
          # main dufs keeps /backups read-only in its own namespace.
          ReadWritePaths = [cfg.seedvault.path];
          NoNewPrivileges = true;
          CapabilityBoundingSet = [""];
          PrivateDevices = true;
          PrivateTmp = true;
          ProtectClock = true;
          ProtectControlGroups = true;
          ProtectHostname = true;
          ProtectKernelLogs = true;
          ProtectKernelModules = true;
          ProtectKernelTunables = true;
          ProtectSystem = "strict";
          DevicePolicy = "closed";
          LockPersonality = true;
          MemoryDenyWriteExecute = true;
          RestrictAddressFamilies = [
            "AF_UNIX"
            "AF_INET"
            "AF_INET6"
            "AF_NETLINK"
          ];
          RestrictNamespaces = true;
          RestrictRealtime = true;
          RestrictSUIDSGID = true;
        };
      };
    })
  ];
}
