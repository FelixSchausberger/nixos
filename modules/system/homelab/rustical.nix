# RustiCal CalDAV/CardDAV server. State is one SQLite database under the
# dpool data tree so the existing sanoid/syncoid pipeline covers it; a daily
# SQLite .backup additionally gives a transactionally consistent copy of the
# live WAL database. RustiCal serves root-absolute paths (frontend assets,
# .well-known redirects, CalDAV/CardDAV and the Nextcloud login flow), so it
# binds loopback behind Caddy's public host vhost and has no MagicDNS subpath
# route.
{
  config,
  inputs,
  lib,
  pkgs,
  ...
}: let
  cfg = config.modules.system.homelab.rustical;

  # Under the same dpool/data tree as the database, so ZFS snapshots and the
  # bpool replica carry the backups too. Root-only because the SQLite file
  # holds all calendars, tasks and contacts.
  backupDir = "/per/mnt/data/backups/rustical";

  # Explicit retention for the daily copies: two weeks on disk. Older
  # snapshots live in the ZFS layers.
  backupKeep = 14;
in {
  options.modules.system.homelab.rustical = {
    enable = lib.mkEnableOption "RustiCal CalDAV/CardDAV server";

    dataPath = lib.mkOption {
      type = lib.types.str;
      default = "/per/mnt/data/services/rustical";
      description = "Directory holding the RustiCal SQLite database";
    };

    port = lib.mkOption {
      type = lib.types.port;
      default = inputs.self.lib.homelabPorts.rustical;
      description = "Loopback HTTP port for RustiCal (Caddy terminates TLS)";
    };

    host = lib.mkOption {
      type = lib.types.str;
      default = "127.0.0.1";
      description = "Bind address for RustiCal; loopback only, Caddy is the front";
    };
  };

  config = lib.mkIf cfg.enable (
    let
      backupScript = pkgs.writeShellApplication {
        name = "rustical-backup";
        runtimeInputs = with pkgs; [coreutils findutils sqlite];
        text = ''
          set -euo pipefail
          db=${lib.escapeShellArg "${cfg.dataPath}/rustical.db"}
          out=${lib.escapeShellArg backupDir}
          keep=${toString backupKeep}

          # A persistent timer can fire during the first boot while rustical
          # is still applying its migrations; wait briefly for the database
          # instead of reporting a failed backup on a fresh host.
          for _ in $(seq 1 60); do
            [ -s "$db" ] && break
            sleep 1
          done
          [ -s "$db" ] || { echo "RustiCal database $db missing or empty" >&2; exit 1; }

          name="rustical-$(date -u +%Y%m%dT%H%M%SZ).db"
          stage="$out/.$name.$$"
          trap 'rm -f "$stage"' EXIT

          # .backup copies a live WAL database transactionally; staging in
          # the target directory keeps the final mv atomic.
          sqlite3 "$db" ".backup '$stage'"
          chmod 0600 "$stage"
          mv -f "$stage" "$out/$name"

          # Retain only the newest daily backups; prune after the new file is
          # published so a failed run never deletes a good copy.
          find "$out" -maxdepth 1 -type f -name 'rustical-*.db' -printf '%f\n' \
            | sort -r \
            | tail -n +$((keep + 1)) \
            | while IFS= read -r old; do
                rm -f -- "$out/$old"
              done
        '';
      };
    in {
      # The upstream module runs RustiCal as a DynamicUser, whose transient
      # UID cannot own the persistent directory on /per. A static system user
      # follows the homepage/AdGuard/ntfy pattern and lets tmpfiles hand over
      # the data directory before the first unit start.
      users.users.rustical = {
        isSystemUser = true;
        group = "rustical";
      };
      users.groups.rustical = {};

      services.rustical = {
        enable = true;
        settings = {
          data_store.sqlite.db_url = "${cfg.dataPath}/rustical.db";
          # Root-absolute app paths: keep the upstream on loopback plain HTTP
          # and let Caddy terminate TLS for the public host vhost.
          http.bind = "${cfg.host}:${toString cfg.port}";
          frontend.enabled = true;
          nextcloud_login.enabled = true;
          dav_push.enabled = true;
        };
      };

      systemd.services.rustical = {
        # Resolve the /per/mnt/data automount before the unit's mount
        # namespace is built: binding the untriggered mount point would hide
        # the real dataset behind an empty directory.
        unitConfig.RequiresMountsFor = [cfg.dataPath];
        serviceConfig = {
          DynamicUser = lib.mkForce false;
          User = lib.mkForce "rustical";
          Group = lib.mkForce "rustical";
          # ProtectSystem=strict only exempts StateDirectory; the database on
          # dpool needs its own writable exemption.
          ReadWritePaths = [cfg.dataPath];
        };
      };

      systemd.tmpfiles.rules = [
        "d ${cfg.dataPath} 0700 rustical rustical -"
        "d ${backupDir} 0700 root root -"
      ];

      # One-time manual bootstrap after deploy:
      #   sudo -u rustical rustical principals create <user> --password
      # The CLI reads /etc/rustical/config.toml and writes the same SQLite
      # file; run it as the service user so WAL/SHM files stay rustical-owned.
      # The frontend signs in at https://dav.<publicDomain>/frontend with that
      # password. DAV clients instead authenticate with an app token (DAV auth
      # only validates app tokens, never the frontend password):
      #   sudo -u rustical rustical --no-migrations principals app-token \
      #     create <user> --name homelab-clients
      # Store the printed token in sops as rustical/app-token (and keep the
      # frontend password as rustical/password). DAVx5 can use the Nextcloud
      # login flow at https://dav.<publicDomain>/index.php/login/v2 instead.
      #
      # Endpoint shape on the host root (no subpath):
      #   /.well-known/caldav|carddav -> /caldav|/carddav
      #   /caldav/principal/<user>/<calendar>/ (collection; GET with Basic
      #   auth returns the full ICS export, text/calendar)
      #   /carddav/principal/<user>/<addressbook>/
      #   /frontend (web UI), /index.php/login/v2 (Nextcloud login flow),
      #   /ping (unauthenticated GET returns "Pong!").
      # Canonical PIM collections (created once by hand in the frontend or
      # via MKCOL/MKCALENDAR before client migration):
      #   personal  /caldav/principal/<user>/personal/  VEVENT only (chroncal,
      #             Thunderbird, Garmin/Homepage exports)
      #   tasks     /caldav/principal/<user>/tasks/     VTODO only (cfait)
      #   contacts  /carddav/principal/<user>/contacts/ CardDAV (vdirsyncer/
      #             khard, Thunderbird)
      # RustiCal 0.20.1 has no anonymous ICS share endpoint; Garmin fetches the
      # authenticated collection export directly, while Homepage's calendar
      # widget (no auth support) consumes a timer-written export file.
      #
      # The shared DAV app token is declared here for the system consumers
      # (garmin-calendar-sync and the Homepage export timer); Home Manager
      # declares the same sops key for cfait/chroncal/vdirsyncer/Thunderbird.
      sops.secrets."rustical/app-token" = {};

      systemd.services.rustical-backup = {
        description = "Back up the RustiCal SQLite database";
        after = ["rustical.service"];
        # Both the database directory and the backup directory live on dpool;
        # resolve its automount before building the service mount namespace.
        unitConfig.RequiresMountsFor = [cfg.dataPath backupDir];
        serviceConfig = {
          Type = "oneshot";
          ProtectSystem = "strict";
          PrivateTmp = true;
          # WAL mode keeps -wal/-shm next to the database; the backup
          # connection needs access there as well as to the output directory.
          ReadWritePaths = [cfg.dataPath backupDir];
          ExecStart = lib.getExe backupScript;
        };
      };

      systemd.timers.rustical-backup = {
        description = "Daily RustiCal SQLite backup";
        wantedBy = ["timers.target"];
        timerConfig = {
          # Awake window, after the daytime backup cluster.
          OnCalendar = "*-*-* 14:00:00";
          Persistent = true;
        };
      };
    }
  );
}
