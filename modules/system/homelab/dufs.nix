# dufs HTTPS/WebDAV frontend for the live data share. Samba and Nextcloud
# stay enabled as the current writers and Nextcloud DAV backend; dufs is the
# lightweight file/WebDAV front bound to loopback behind Caddy's public host
# vhost. dufs has no LOCK/UNLOCK support, so WebDAV clients that require
# locking are unsupported; the Obsidian vault stays on Syncthing.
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
  ...
}: let
  cfg = config.modules.system.homelab.dufs;

  # Read-only over WebDAV: the notes vault is written by Syncthing only,
  # backups collects device/service dumps and the vaultwarden DR folder is
  # written by its generator. dufs must never mutate them.
  readOnlyPaths = [
    "${cfg.dataPath}/notes"
    "${cfg.dataPath}/backups"
    "${cfg.dataPath}/services/vaultwarden-dr"
  ];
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
  };

  config = lib.mkIf cfg.enable {
    # Retained from the Samba share for the existing ACL consumers (calibre-web,
    # syncthing-vault, backups, archive, vaultwarden DR). The dufs service user
    # gets it as its primary group so ACLs apply without a supplementary group.
    users.groups.sambashare = {};
    users.users.dufs = {
      isSystemUser = true;
      group = "sambashare";
    };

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
        # members (Nextcloud/Samba/Syncthing share the tree via sambashare);
        # 0002 keeps new files group-writable.
        UMask = lib.mkForce "0002";
        # Mask root-visible ZFS snapshots out of the service namespace.
        InaccessiblePaths = ["${cfg.dataPath}/.zfs"];
        # Kernel-enforce the read-only paths even if a DUFS_AUTH rule is
        # misconfigured; these are nested inside the module's ReadWritePaths
        # and are applied after it, so the more specific read-only bind wins.
        ReadOnlyPaths = readOnlyPaths;
      };
    };
  };
}
