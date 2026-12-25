{
  inputs,
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.modules.system.homelab.immich;

  # Returns tmpfiles rules for a subdirectory, using a symlink if fastPath is set,
  # otherwise a plain directory. Immich follows symlinks transparently.
  subdir = name: fastPath:
    if fastPath != null
    then [
      "d ${fastPath} 0700 immich immich -"
      "f ${fastPath}/.immich 0600 immich immich - immich"
      # Remove existing directory if present before creating symlink (L+ replaces)
      "L+ ${cfg.dataPath}/${name} - - - - ${fastPath}"
    ]
    else [
      "d ${cfg.dataPath}/${name} 0700 immich immich -"
      "f ${cfg.dataPath}/${name}/.immich 0600 immich immich - immich"
    ];
in {
  options.modules.system.homelab.immich = {
    enable = lib.mkEnableOption "Immich photo backup server";
    dataPath = lib.mkOption {
      type = lib.types.str;
      default = "/per/mnt/data/services/immich";
      description = "Path for Immich media library (library/, upload/, profile/, backups/)";
    };
    thumbsPath = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = ''
        Override path for the thumbs/ subdirectory. When set, a symlink is
        created at dataPath/thumbs pointing here. Use a fast NVMe path to
        avoid random-read latency on slow SATA drives during timeline scrolling.
      '';
    };
    encodedVideoPath = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = ''
        Override path for the encoded-video/ subdirectory. When set, a symlink
        is created at dataPath/encoded-video pointing here.
      '';
    };
    port = lib.mkOption {
      type = lib.types.port;
      default = inputs.self.lib.homelabPorts.immich;
      description = "HTTP port for Immich web UI";
    };
    host = lib.mkOption {
      type = lib.types.str;
      default = "127.0.0.1";
      description = "Bind address for Immich server";
    };
    openFirewall = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Open firewall for Immich HTTP port";
    };
  };

  config = lib.mkIf cfg.enable {
    services.immich = {
      enable = true;
      inherit (cfg) host port openFirewall;
      mediaLocation = cfg.dataPath;
      environment.IMMICH_METRICS = "true";
    };

    # Immich's module owns its PostgreSQL database, role and extension setup;
    # keep the defaults explicit so the database/user pair does not depend on
    # another module's database configuration.
    services.immich.database = {
      enable = true;
      createDB = true;
      name = "immich";
      user = "immich";
    };

    # Redis 8.12 warns on Event loop cycle off-CPU time; this cache does not need the latency diagnostic.
    services.redis.servers.immich.settings."off-cpu-tracking" = false;

    # Thumbnail serving is CPU-bound; 3 cores prevents request queuing under load.
    # Memory limits sized for 16GB host leaving headroom for ZFS ARC and other services.
    # BindReadOnlyPaths exposes the curated photo library read-only. Immich
    # refuses import paths inside IMMICH_MEDIA_LOCATION, so the library lives
    # outside it; read-only keeps Immich from moving or deleting files it does
    # not own.
    systemd.services.immich-server.serviceConfig = {
      MemoryMax = "4G";
      MemoryHigh = "3G";
      CPUQuota = "300%";
      BindReadOnlyPaths = ["/per/mnt/data/media/pictures"];
    };

    # ML inference runs during photo analysis, not during normal browsing.
    # Sized at ~2x the worker's steady RSS (~1-2G); a larger ceiling lets an
    # ML burst together with the ZFS ARC exceed 16G and swap out
    # latency-sensitive services (observed 2026-10).
    systemd.services.immich-machine-learning.serviceConfig = {
      MemoryMax = "4G";
      MemoryHigh = "3G";
      CPUQuota = "200%";
    };

    sops.secrets."immich/admin-password" = {
      owner = "immich";
    };

    # Homepage widget credential: consumed as a sops template placeholder,
    # so no service user needs the file and it stays root-owned.
    sops.secrets."immich/homepage-api-key" = {};

    systemd.timers.immich-admin-setup = {
      description = "Timer for Immich admin user creation (non-blocking)";
      wantedBy = ["timers.target"];
      timerConfig = {
        OnBootSec = "2min";
        OnUnitActiveSec = "1h";
      };
    };

    systemd.services.immich-admin-setup = {
      description = "Create Immich admin user from sops secret";
      after = ["immich-server.service"];
      wants = ["immich-server.service"];
      # immich-server is Type=simple, so `after` only orders against the
      # process spawn: the API runs database migrations for over a minute at
      # boot, and a comin switch can restart it at any time, including while
      # the hourly timer fires. Gate on the liveness endpoint the blackbox
      # probe already uses so the sign-up POST only runs once it answers.
      serviceConfig = {
        Type = "oneshot";
        User = "immich";
        ExecStartPre = "${lib.getExe pkgs.curl} --fail --silent --show-error --retry 30 --retry-delay 5 --retry-all-errors --max-time 5 http://localhost:${toString cfg.port}/api/server/ping";
        # A readiness miss must not leave the unit failed until the next
        # hourly tick; retrying the POST is safe because sign-up answers 409
        # once the admin exists.
        Restart = "on-failure";
        RestartSec = "30s";
      };
      unitConfig = {
        # Five attempts over half an hour cover a slow boot and a switch,
        # then stop so a real fault stays visible.
        StartLimitBurst = 5;
        StartLimitIntervalSec = 1800;
      };
      script = ''
        PASSWORD=$(cat ${config.sops.secrets."immich/admin-password".path})
        PORT=${toString cfg.port}

        HTTP_CODE=$(${lib.getExe pkgs.curl} -s -o /dev/null -w "%{http_code}" \
          -X POST http://localhost:$PORT/api/auth/admin-sign-up \
          -H "Content-Type: application/json" \
          -d "{\"email\":\"fel.schausberger@gmail.com\",\"name\":\"Felix\",\"password\":\"$PASSWORD\"}")

        case "$HTTP_CODE" in
          201)
            ${lib.getExe' pkgs.postgresql "psql"} -h /run/postgresql -d immich -c \
              "UPDATE \"user\" SET \"shouldChangePassword\"=false WHERE email='fel.schausberger@gmail.com';"
            ;;
          400|409)
            # Admin already exists. Re-run the flag correction anyway: if a
            # previous run created the user but failed before clearing
            # shouldChangePassword, later 409s must self-heal the flag
            # instead of exiting 0 silently forever.
            ${lib.getExe' pkgs.postgresql "psql"} -h /run/postgresql -d immich -c \
              "UPDATE \"user\" SET \"shouldChangePassword\"=false WHERE email='fel.schausberger@gmail.com' AND \"shouldChangePassword\"=true;" \
              | ${lib.getExe pkgs.gnugrep} -q "UPDATE 0" || \
              echo "Corrected shouldChangePassword for existing admin"
            ;;
          *)
            echo "Unexpected HTTP response from admin-sign-up: $HTTP_CODE"
            exit 1
            ;;
        esac
      '';
    };
    systemd.tmpfiles.rules =
      [
        "d ${cfg.dataPath} 0700 immich immich -"
        "d ${cfg.dataPath}/backups 0700 immich immich -"
        "d ${cfg.dataPath}/library 0700 immich immich -"
        "d ${cfg.dataPath}/profile 0700 immich immich -"
        "d ${cfg.dataPath}/upload 0700 immich immich -"
        "f ${cfg.dataPath}/backups/.immich 0600 immich immich - immich"
        "f ${cfg.dataPath}/library/.immich 0600 immich immich - immich"
        "f ${cfg.dataPath}/profile/.immich 0600 immich immich - immich"
        "f ${cfg.dataPath}/upload/.immich 0600 immich immich - immich"
        # User-curated media: a real directory outside IMMICH_MEDIA_LOCATION,
        # exposed read-only, referenced as an external library import path.
        # Imports keep owner-only modes, so the service user gets read access
        # through an ACL; the default entry covers files added below the root
        # later. Existing subtrees need one recursive
        # `setfacl -R -m u:immich:rX,d:u:immich:rX <library>`.
        "d /per/mnt/data/media/pictures 0755 schausberger users -"
        "a+ /per/mnt/data/media/pictures - - - - u:immich:rX,d:u:immich:rX"
      ]
      ++ subdir "thumbs" cfg.thumbsPath
      ++ subdir "encoded-video" cfg.encodedVideoPath;

    environment.persistence."/per".directories = [
      "/var/lib/immich"
    ];
  };
}
