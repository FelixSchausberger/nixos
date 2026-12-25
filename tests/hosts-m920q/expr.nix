# Test: m920q host configuration builds correctly
{flake, ...}: let
  inherit (flake.nixosConfigurations.m920q) config;
  inherit (flake.nixosConfigurations.m920q.pkgs) lib;

  homeConfig = config.home-manager.users.schausberger;
in {
  # Test: Host name is set correctly
  hostname = config.networking.hostName;

  # Test: the bash-to-fish transition only runs in interactive shells, and
  # probes the absolute binary it execs. A non-interactive login shell that
  # sources .bashrc must stay bash.
  fish_transition_interactive_only =
    lib.hasInfix ''$- == *i*'' homeConfig.programs.bash.bashrcExtra;
  fish_transition_probes_exec_binary =
    lib.hasInfix "__fish_bin=" homeConfig.programs.bash.bashrcExtra
    && lib.hasInfix ''timeout 5s "$__fish_bin"'' homeConfig.programs.bash.bashrcExtra;

  # Test: GUI stack is present but the session starts on demand
  is_gui = config.hostConfig.isGui;
  auto_start_session = config.hostConfig.autoStartSession;
  session_on_demand_enabled = config.modules.system.sessionOnDemand.enable;
  wm_count = builtins.length config.hostConfig.wms;

  # Test: Performance profile set to server-efficiency
  performance_profile = config.hostConfig.performanceProfile;

  # Test: NetworkManager disabled, networkd enabled
  networkmanager_disabled = !config.networking.networkmanager.enable;
  networkd_enabled = config.networking.useNetworkd;

  # Test: Static IP configured on eno1
  has_static_address = builtins.elem "192.168.178.2/24" (config.systemd.network.networks."10-eno1".address or []);
  has_gateway = builtins.elem "192.168.178.1" (config.systemd.network.networks."10-eno1".gateway or []);

  # Test: Homelab modules enabled
  containers_enabled = config.modules.system.containers.enable;

  # Test: Key homelab services enabled
  adguardhome_enabled = config.modules.system.homelab.adguardhome.enable;
  immich_enabled = config.modules.system.homelab.immich.enable;
  jellyfin_enabled = config.modules.system.homelab.jellyfin.enable;
  navidrome_enabled = config.modules.system.homelab.navidrome.enable;
  rustical_enabled = config.modules.system.homelab.rustical.enable;
  dufs_enabled = config.modules.system.homelab.dufs.enable;
  caddy_proxy_enabled = config.modules.system.homelab.caddyProxy.enable;
  homepage_enabled = config.modules.system.homelab.homepage.enable;
  ntfy_enabled = config.modules.system.homelab.ntfy.enable;
  # Subscriber gauge on the main listener: feeds the tailscale peer monitor's
  # deliverability check (tunnel up is not the same as messages delivered).
  ntfy_metrics_enabled = config.services.ntfy-sh.settings.enable-metrics or false;
  ssh_enabled = config.modules.system.ssh.enable;
  ssh_socket_activation = config.services.openssh.startWhenNeeded;
  pq_kex_enabled = builtins.elem "mlkem768x25519-sha256" config.services.openssh.settings.KexAlgorithms;
  zellij_web_enabled = config.modules.system.homelab.zellijWeb.enable;
  opencode_web_enabled = config.modules.system.homelab.opencodeWeb.enable;
  tailscale_openssh_enabled = config.modules.system.homelab.tailscale.openSSH;

  # Test: Tailscale configured with route advertising
  tailscale_enabled = config.modules.system.homelab.tailscale.enable;
  tailscale_routes = config.modules.system.homelab.tailscale.advertiseRoutes;
  has_192_168_178_route = builtins.elem "192.168.178.0/24" config.modules.system.homelab.tailscale.advertiseRoutes;

  # Test: Maintenance with deferred restarts
  maintenance_enabled = config.modules.system.maintenance.enable;
  deferred_restarts_enabled = config.modules.system.maintenance.deferredRestarts.enable;
  has_deferred_services = config.modules.system.maintenance.deferredRestarts.services != [];

  # Test: Power management profile
  power_management_enabled = config.hardware.profiles.powerManagement.enable;
  power_lan_interface = config.hardware.profiles.powerManagement.lanInterface;

  # Test: Smartd monitoring
  smartd_enabled = config.services.smartd.enable;
  # Test: Quiet hours (00:00-09:00 bedroom window). smartd slots have the
  # (S|L)/../.././HH shape; guard that no slot starts inside the window.
  smartd_schedule = config.services.smartd.defaults.autodetected;
  smartd_schedule_quiet_safe =
    builtins.match
    ".*(S/../../\\./0[0-8]|L/../../\\./0[0-8]).*"
    config.services.smartd.defaults.autodetected
    == null;
  # Test: determinate-nixd GC activity reaches Grafana as a textfile
  # metric, so a managed collector that comes back on is visible.
  nixd_gc_metric =
    builtins.elem "--collector.textfile.directory=/var/lib/node-exporter/textfile"
    config.services.prometheus.exporters.node.extraFlags;

  # Test: the stable machine-id is seeded into the initrd (systemd requires it
  # at the initrd -> host transition) and is byte-identical to /etc/machine-id,
  # so journald cannot write a boot under a different machine-id than journalctl
  # later reads.
  machine_id_in_initrd =
    config.boot.initrd.systemd.contents."/etc/machine-id".source
    == config.environment.etc."machine-id".source;
  machine_id_readonly = config.environment.etc."machine-id".mode == "0444";

  # Test: Backup configured
  backup_enabled = config.modules.system.homelab.backup.enable;

  # The cold archive is a noauto child dataset; the sync must require its
  # mount unit or rsync would write into the parent backup dataset's empty
  # directory.
  archive_sync_requires_child_mount =
    builtins.elem "per-mnt-backup-archive.mount" config.systemd.services.archive-app-sync.requires;

  # dufs front for the data share: dedicated service user in the sambashare
  # group, group-writable umask so Syncthing and the other share consumers
  # keep sharing the tree, `.zfs` masked in the unit namespace instead of
  # relying on `hidden`, and the read-only paths enforced both in DUFS_AUTH
  # and the mount namespace.
  dufs_unit = let
    svc = config.systemd.services.dufs;
    dataPath = config.modules.system.homelab.dufs.dataPath;
    auth = config.sops.templates."dufs/env".content;
  in {
    user = svc.serviceConfig.User;
    group = svc.serviceConfig.Group;
    umask = svc.serviceConfig.UMask;
    serve_path = toString config.services.dufs.servePath;
    bind = config.services.dufs.bindAddresses;
    port = config.services.dufs.port;
    masks_zfs = builtins.elem "${dataPath}/.zfs" svc.serviceConfig.InaccessiblePaths;
    readonly_paths =
      builtins.all (p: builtins.elem p svc.serviceConfig.ReadOnlyPaths) [
        "${dataPath}/notes"
        "${dataPath}/backups"
        "${dataPath}/services/vaultwarden-dr"
      ];
    requires_data_mount = builtins.elem dataPath svc.unitConfig.RequiresMountsFor;
    sops_env_file = builtins.elem config.sops.templates."dufs/env".path svc.serviceConfig.EnvironmentFile;
    auth_root_rw = lib.hasInfix "@/:rw" auth;
    auth_readonly_rules =
      lib.hasInfix "/notes:ro" auth
      && lib.hasInfix "/backups:ro" auth
      && lib.hasInfix "/services/vaultwarden-dr:ro" auth;
    auth_uses_placeholder = lib.hasInfix "<SOPS:" auth;
    allow_upload = config.services.dufs.settings."allow-upload";
    allow_delete = config.services.dufs.settings."allow-delete";
    allow_search = config.services.dufs.settings."allow-search";
    allow_archive = config.services.dufs.settings."allow-archive";
  };

  # Read-only archive endpoint: same dedicated user, no writable paths,
  # `.zfs` masked, read-only auth from sops, and the noauto archive dataset
  # mount required before the mount namespace is built.
  dufs_archive_unit = let
    svc = config.systemd.services.dufs-archive;
    archive = config.modules.system.homelab.archive;
    auth = config.sops.templates."dufs-archive/env".content;
  in {
    enabled = archive.enable;
    inherit (archive) port;
    user = svc.serviceConfig.User;
    group = svc.serviceConfig.Group;
    masks_zfs = builtins.elem "${archive.path}/.zfs" svc.serviceConfig.InaccessiblePaths;
    readonly_path = builtins.elem archive.path svc.serviceConfig.ReadOnlyPaths;
    no_writable_paths = !(svc.serviceConfig ? ReadWritePaths);
    strict_system = svc.serviceConfig.ProtectSystem == "strict";
    requires_archive_mount = builtins.elem archive.path svc.unitConfig.RequiresMountsFor;
    sops_env_file = builtins.elem config.sops.templates."dufs-archive/env".path svc.serviceConfig.EnvironmentFile;
    auth_readonly = lib.hasInfix "@/" auth && !(lib.hasInfix ":rw" auth);
    auth_uses_placeholder = lib.hasInfix "<SOPS:" auth;
  };

  # Writable Seedvault dufs endpoint: dedicated service user/group, group
  # umask, only the dedicated backups directory writable, sops auth rule, and
  # the group-shared tmpfiles directory with unchanged /backups rules.
  dufs_seedvault_unit = let
    svc = config.systemd.services.dufs-seedvault;
    dufs = config.modules.system.homelab.dufs;
    inherit (dufs) seedvault;
    auth = config.sops.templates."dufs-seedvault/env".content;
  in {
    enabled = seedvault.enable;
    inherit (seedvault) port;
    bind = seedvault.host;
    inherit (seedvault) path;
    user = svc.serviceConfig.User;
    group = svc.serviceConfig.Group;
    umask = svc.serviceConfig.UMask;
    strict_system = svc.serviceConfig.ProtectSystem == "strict";
    readwrite_paths = svc.serviceConfig.ReadWritePaths == [seedvault.path];
    no_readonly_paths = !(svc.serviceConfig ? ReadOnlyPaths);
    masks_zfs = builtins.elem "${dufs.dataPath}/.zfs" svc.serviceConfig.InaccessiblePaths;
    requires_data_mount = builtins.elem dufs.dataPath svc.unitConfig.RequiresMountsFor;
    sops_env_file = builtins.elem config.sops.templates."dufs-seedvault/env".path svc.serviceConfig.EnvironmentFile;
    auth_user = lib.hasInfix "DUFS_AUTH=seedvault:" auth;
    auth_root_rw = lib.hasInfix "@/:rw" auth;
    auth_uses_placeholder = lib.hasInfix "<SOPS:" auth;
    dir_rule = builtins.elem "d ${seedvault.path} 0775 dufs sambashare -" config.systemd.tmpfiles.rules;
    default_acl_rule = builtins.elem "a+ ${seedvault.path} - - - - g:sambashare:rwx,d:g:sambashare:rwx" config.systemd.tmpfiles.rules;
    backups_acl_unchanged =
      builtins.elem "a+ ${dufs.dataPath}/backups - - - - d:u::rwx,d:g::rwx,d:o::---"
      config.systemd.tmpfiles.rules;
  };

  dufs_secrets_declared =
    (config.sops.secrets ? "dufs/password")
    && (config.sops.secrets ? "dufs/archive-password")
    && (config.sops.secrets ? "dufs/seedvault-password");

  # Samba is retired: no module option, units, firewall ports, secret or
  # persistence directory remain; the shared sambashare group, the main user's
  # membership and the data-share ACL/tmpfiles rules moved to the dufs module
  # with unchanged effective permissions.
  samba_retired = let
    dataShareRules = [
      "d /per/mnt/data 0775 root sambashare -"
      "a+ /per/mnt/data - - - - g:sambashare:rwx,d:g:sambashare:rwx"
      "a+ /per/mnt/data/notes - - - - g:sambashare:rx,d:g:sambashare:rx"
      "a+ /per/mnt/data/documents - - - - g:sambashare:rwx,d:g:sambashare:rwx"
      "d /per/mnt/data/inbox 0775 schausberger users -"
      "a+ /per/mnt/data/projects - - - - g:sambashare:rwx,d:g:sambashare:rwx"
      "a+ /per/mnt/data/projects/cad - - - - g:sambashare:rwx,d:g:sambashare:rwx"
      "a+ /per/mnt/data/inbox - - - - g:sambashare:rwx,d:g:sambashare:rwx"
      "d /per/mnt/data/backups 0750 schausberger sambashare -"
      "a+ /per/mnt/data/backups - - - - d:u::rwx,d:g::rwx,d:o::---"
    ];
    persistedDirectories = config.environment.persistence."/per".directories;
  in {
    option_absent = !(config.modules.system.homelab ? samba);
    service_disabled = !config.services.samba.enable;
    no_units =
      !(config.systemd.services ? "samba-smbd")
      && !(config.systemd.services ? "samba-setpasswd");
    no_firewall_ports =
      !(builtins.elem 139 config.networking.firewall.allowedTCPPorts)
      && !(builtins.elem 445 config.networking.firewall.allowedTCPPorts);
    secret_removed = !(config.sops.secrets ? "samba/user-password");
    no_persistence =
      !(
        builtins.any
        (d:
          (
            if builtins.isAttrs d
            then d.directory
            else d
          )
          == "/var/lib/samba")
        persistedDirectories
      );
    group_retained = config.users.groups ? sambashare;
    main_user_in_group = builtins.elem "sambashare" config.users.users.schausberger.extraGroups;
    data_share_acl_rules =
      builtins.all (rule: builtins.elem rule config.systemd.tmpfiles.rules) dataShareRules;
  };

  vault_mount_removed = !(config.modules.system.homelab ? vaultMount) && !(config.systemd.services ? "vault-mount");

  # RustiCal PIM cutover: one shared app token feeds DAV clients and the
  # server-side exports; Garmin reads the authenticated personal collection
  # directly and Homepage consumes a timer-written export through Caddy.
  rustical_pim_wiring = let
    garminEnv = config.sops.templates."garmin-calendar/env".content;
    exportEnv = config.sops.templates."homepage-calendar-export/env".content;
    homepageServices = builtins.readFile config.environment.etc."homepage-dashboard/services.yaml".source;
    caldavBase = "https://dav.schausberger.dev";
  in {
    system_token_declared = config.sops.secrets ? "rustical/app-token";
    garmin_after_rustical = builtins.elem "rustical.service" config.systemd.services.garmin-calendar-sync.after;
    garmin_uses_rustical_url =
      lib.hasInfix "/caldav/principal/admin/personal/" garminEnv
      && lib.hasInfix "ICS_TOKEN=${config.sops.placeholder."rustical/app-token"}" garminEnv
      && !(lib.hasInfix "nextcloud" garminEnv)
      && !(lib.hasInfix "NC_" garminEnv);
    homepage_export_timer = builtins.elem "timers.target" config.systemd.timers.homepage-calendar-export.wantedBy;
    homepage_export_after_rustical = builtins.elem "rustical.service" config.systemd.services.homepage-calendar-export.after;
    homepage_export_env = lib.hasInfix "RUSTICAL_TOKEN=${config.sops.placeholder."rustical/app-token"}" exportEnv;
    homepage_calendar_uses_export = lib.hasInfix "https://home.schausberger.dev/calendar.ics" homepageServices;
    homepage_nextcloud_ics_env_removed =
      !(lib.hasInfix "HOMEPAGE_VAR_NEXTCLOUD_ICS_URL" config.sops.templates."homepage/env".content)
      && !(config.sops.secrets ? "nextcloud/calendar-ics-share-url");
    vault_app_password_removed = !(config.sops.secrets ? "nextcloud/vault-app-password");
    # Home Manager clients all read the same app-token secret, and the old
    # Nextcloud contact/calendar accounts are gone from the declared configs.
    home_token_declared = homeConfig.sops.secrets ? "rustical/app-token";
    home_nextcloud_pim_secret_removed = !(homeConfig.sops.secrets ? "nextcloud/calendar-app-password");
    home_urls_rustical =
      homeConfig.accounts.contact.accounts.rustical.remote.url
      == "${caldavBase}/carddav/principal/admin/contacts/"
      && !(homeConfig.accounts.contact.accounts ? nextcloud);
    home_vault_path = homeConfig.modules.home.tui.vault.path;
    home_vault_registry_has_canonical =
      lib.hasInfix homeConfig.modules.home.tui.vault.path homeConfig.xdg.configFile."obsidian/obsidian.json".text;
  };

  # Nextcloud is retired: no module option, service stack, persistence,
  # firewall port, proxy route, rewrite, backup route or declared secret
  # remains. Immich's database and dump keep PostgreSQL and its backup.
  nextcloud_retired = let
    persisted = config.environment.persistence."/per".directories;
    hasDir = dir:
      builtins.any (d:
        (
          if builtins.isAttrs d
          then d.directory
          else d
        )
        == dir)
      persisted;
    adguardRewrites = config.services.adguardhome.settings.filtering.rewrites or [];
  in {
    option_absent = !(config.modules.system.homelab ? nextcloud);
    no_services = builtins.all (s: !(builtins.hasAttr s config.systemd.services)) [
      "nextcloud-setup"
      "nextcloud-cron"
      "nextcloud-cleanup"
      "nextcloud-external-storage"
      "nextcloud-scan-external"
      "nextcloud-sync-excludes"
      "nextcloud-mail-password"
      "nextcloud-bruteforce-bypass"
      "nextcloud-update-plugins"
    ];
    no_web_stack =
      !config.services.nginx.enable
      && !(config.services.redis.servers ? nextcloud);
    no_persistence =
      !(hasDir "/var/lib/nextcloud")
      && !(hasDir "/var/lib/nginx");
    secrets_removed =
      !(config.sops.secrets ? "nextcloud/admin-password")
      && !(config.sops.secrets ? "nextcloud/calendar-app-password")
      && !(config.sops.secrets ? "nextcloud/calendar-ics-share-url")
      && !(config.sops.secrets ? "nextcloud/vault-app-password")
      && !(config.sops.secrets ? "mailbox/nextcloud");
    homepage_env_removed = !(lib.hasInfix "NEXTCLOUD" config.sops.templates."homepage/env".content);
    firewall_port_removed = !(builtins.elem 8081 config.networking.firewall.allowedTCPPorts);
    caddy_vhost_absent = !(config.services.caddy.virtualHosts ? "cloud.schausberger.dev");
    adguard_rewrite_removed =
      !(builtins.any (r: r.domain == "cloud.schausberger.dev") adguardRewrites);
    backup_route_absent =
      !(config.modules.system.homelab.backup.status.routes ? "postgres-nextcloud");
    postgres_backup_immich_only = config.services.postgresqlBackup.databases == ["immich"];
    immich_database_handled =
      config.services.immich.database.enable
      && config.services.immich.database.createDB
      && config.services.immich.database.name == "immich"
      && config.services.immich.database.user == "immich"
      && config.services.postgresql.enable
      && builtins.elem "immich" config.services.postgresql.ensureDatabases
      && builtins.any (u: u.name == "immich") config.services.postgresql.ensureUsers;
  };

  # The calendar export timer fires every 5 minutes: the unit start limit has
  # to clear the six scheduled starts per half-hour window, while a persistent
  # failure loop still has to exhaust the limit so the unit turns failed.
  homepage_export_start_limit = let
    unit = config.systemd.services.homepage-calendar-export;
    timer = config.systemd.timers.homepage-calendar-export;
    interval = unit.unitConfig.StartLimitIntervalSec;
    burst = unit.unitConfig.StartLimitBurst;
    timerSeconds = builtins.match "([0-9]+)min" timer.timerConfig.OnUnitActiveSec;
    cadence = lib.toInt (builtins.head timerSeconds) * 60;
    restart = 30;
  in {
    inherit burst interval;
    timer_interval = timer.timerConfig.OnUnitActiveSec;
    covers_timer = interval > 0 && burst > interval / cadence;
    trips_on_restart_loop =
      unit.serviceConfig.RestartSec
      == "${toString restart}s"
      && burst < interval / restart;
  };

  # Test: desktop-power helper is packaged and the HTTP power-relay is gone
  desktop_power_helper =
    builtins.any (
      p: (p.pname or "") == "desktop-power" || (p.name or "") == "desktop-power"
    )
    config.environment.systemPackages;
  power_relay_service_absent = !(config.systemd.services ? "power-relay");
  power_relay_option_absent = !(config.modules.system.homelab ? powerRelay);

  # Test: trippy's privilege grant. The wrapper is the only reason `trip` can
  # trace without sudo - the plain package cannot open a raw socket on Linux -
  # so pin both the capability it carries and the wrapper name the PATH
  # precedence in hosts/shared.nix depends on.
  trippy_wrapper_program = config.security.wrappers.trip.program or null;
  trippy_wrapper_capabilities = config.security.wrappers.trip.capabilities or null;

  # Test: the Mac's AirPlay client reports uptime instead of wall-clock time
  # in its timestamps; with UxPlay's default timestamp sync the first mirror
  # after the client has been idle stalls on its first frame. The gui unit is
  # the one m920q runs.
  uxplay_vsync_disabled =
    builtins.match ".*-vsync no.*" (toString config.systemd.user.services.uxplay.serviceConfig.ExecStart) != null;

  # Test: production runs the GUI receiver, not the headless mode the
  # streaming VM test exercises. The gui unit renders through waylandsink and
  # follows the niri session; the headless HDMI-hotplug unit and udev rule
  # must be absent here.
  uxplay_gui_uses_waylandsink =
    builtins.match ".*waylandsink.*" (toString config.systemd.user.services.uxplay.serviceConfig.ExecStart) != null;
  uxplay_gui_binds_to_niri_session =
    config.systemd.user.services.uxplay.bindsTo
    == ["niri-session.target"]
    && config.systemd.user.services.uxplay.after == ["niri-session.target"];
  uxplay_gui_started_with_niri_session =
    config.systemd.user.services.uxplay.wantedBy == ["niri-session.target"];
  no_headless_uxplay_unit = !(config.systemd.services ? uxplay-hotplug);
  no_headless_uxplay_rule = !(lib.hasInfix "uxplay-hotplug" config.services.udev.extraRules);
}
