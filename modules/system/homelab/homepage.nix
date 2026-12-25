{
  config,
  inputs,
  lib,
  pkgs,
  ...
}: let
  cfg = config.modules.system.homelab.homepage;
  hl = config.modules.system.homelab;
  inherit (lib) mkIf;

  tailscaleServe = import ../../../lib/tailscale-serve.nix {inherit pkgs;};

  # Loopback URL for probes. The dashboard runs on the m920q itself, so site
  # monitors and widgets reach services over 127.0.0.1 instead of going out
  # through the tailnet name the card links to. Probes are HTTP only: the
  # service runs with an empty CapabilityBoundingSet, which rules out the ICMP
  # that `ping:` would need, while siteMonitor is a HEAD request with a GET
  # fallback (405 from Navidrome therefore still reads as up).
  local = port: "http://127.0.0.1:${toString port}";

  # Absolute URL for a service behind Caddy. Without a publicDomain the
  # services share the MagicDNS hostname as path routes; with one, each
  # service owns a subdomain and the path is relative to that origin.
  svc = name: path:
    if hl.caddyProxy.publicDomain != null
    then "https://${name}.${hl.caddyProxy.publicDomain}${path}"
    else "https://${hl.caddyProxy.tailnetDomain}${path}";

  # Origin serving the dashboard's wallpaper files. In the public layout the
  # dashboard and its /bg routes share home.<domain>; otherwise /bg lives on
  # the MagicDNS Caddy vhost while the dashboard itself uses its Serve port.
  wallpaperOrigin =
    if hl.caddyProxy.publicDomain != null
    then "https://home.${hl.caddyProxy.publicDomain}"
    else "https://${hl.caddyProxy.tailnetDomain}";

  # Ports with no module option behind them: jellyfin.nix follows the nixpkgs
  # default and ntfy.nix hardcodes its own listener, so each number is pinned
  # once here instead of repeated per URL.
  jellyfinPort = 8096;
  ntfyPort = 2586;

  # Crisp wallpaper the dashboard paints behind the cards. The name is an
  # option (default = the window manager's wallpaper) resolved against
  # lib/wallpapers.nix; caddy-proxy.nix serves the same file at /bg/<file>.
  # The *_blurred variant is deliberately not used: its soft frame exists for
  # the niri overview, not the dashboard.
  backgroundFile =
    inputs.self.lib.wallpapers.available.${cfg.backgroundWallpaper}
    or (throw "modules.system.homelab.homepage.backgroundWallpaper '${cfg.backgroundWallpaper}' is not in lib/wallpapers.nix (have: ${builtins.concatStringsSep ", " (builtins.attrNames inputs.self.lib.wallpapers.available)})");

  # Homepage's calendar ical integration fetches its URL server-side without
  # credential support and RustiCal has no anonymous share endpoint. This
  # timer script fetches RustiCal's authenticated personal export with the
  # shared app token and publishes it atomically into a runtime directory that
  # Caddy serves on the dashboard origin at /calendar.ics.
  calendarExportUrl = "http://127.0.0.1:${toString hl.rustical.port}/caldav/principal/admin/personal/";
  calendarExportScript = pkgs.writeShellApplication {
    name = "homepage-calendar-export";
    runtimeInputs = [pkgs.coreutils pkgs.curl];
    text = ''
      set -euo pipefail
      out=/run/rustical-export/calendar.ics
      tmp="$out.tmp.$$"
      trap 'rm -f "$tmp"' EXIT
      # Feed the credential config on stdin so the token never appears in the
      # process command line.
      printf 'user = "admin:%s"\n' "$RUSTICAL_TOKEN" |
        curl --config - --fail --silent --show-error \
          --retry 5 --retry-delay 2 --retry-connrefused --max-time 30 \
          --output "$tmp" ${lib.escapeShellArg calendarExportUrl}
      chmod 0644 "$tmp"
      mv -f "$tmp" "$out"
    '';
  };

  # The GitHub widgets read the existing sops github/token (the same secret the
  # git client and nix netrc use). It is declared by modules/system/sops-common.nix,
  # so presence is the gate rather than homepage.enable alone: a host without
  # sops has no token and the repository card is dropped instead of rendering a
  # placeholder that never resolves.
  githubAvailable = config.sops.secrets ? "github/token";
  githubHeaders = {
    Accept = "application/vnd.github+json";
    Authorization = "Bearer {{HOMEPAGE_VAR_GITHUB_TOKEN}}";
    User-Agent = "homepage";
  };

  # Home Assistant counts (people home, lights and switches on). The widget's
  # template rows are rendered by HA's /api/template, which the API gates on an
  # admin user, so the token has to belong to an admin account - use a
  # dedicated one rather than the daily driver. Presence of the secret is the
  # gate for the same reason as githubAvailable: until the token is minted and
  # declared, the card renders without a widget instead of 401ing on every
  # poll. A non-admin token would only fetch single entity states.
  haValuesAvailable = hl.smartHome.enable && config.sops.secrets ? "homeassistant/token";

  # Host gauges for the Infrastructure cards. Each host's own node_exporter is
  # scraped into the local Prometheus (jobs "node" for m920q's loopback and
  # "node-desktop" for the gaming PC over the LAN), so one PromQL query per
  # block reads the same numbers the resources widget used to show locally.
  # A powered-off host returns an empty vector, so its blocks read "-" (the
  # desktop's graceful "off" state) and the desktop is intentionally excluded
  # from the NodeExporterDown rule.
  mkHostMetrics = host: [
    {
      label = "CPU";
      query = ''100 * (1 - avg(rate(node_cpu_seconds_total{mode="idle",host="${host}"}[5m])))'';
      format = {
        type = "number";
        options.maximumFractionDigits = 0;
        suffix = "%";
      };
    }
    {
      label = "Memory";
      query = ''100 * (1 - node_memory_MemAvailable_bytes{host="${host}"} / node_memory_MemTotal_bytes{host="${host}"})'';
      format = {
        type = "number";
        options.maximumFractionDigits = 0;
        suffix = "%";
      };
    }
    {
      label = "Disk";
      # One mountpoint only: the widget renders the first series of the result,
      # so the pseudo-filesystem filter keeps the size floor meaningful.
      query = ''node_filesystem_avail_bytes{host="${host}",mountpoint="/",fstype!~"tmpfs|ramfs|squashfs|overlay|devtmpfs|efivarfs|iso9660|mqueue|hugetlbfs"}'';
      format.type = "bytes";
    }
    {
      label = "Uptime";
      query = ''time() - node_boot_time_seconds{host="${host}"}'';
      format.type = "duration";
    }
  ];

  # Composite health metrics per monitored host (journald + systemd + procfs,
  # not just the node_exporter gauges). m920q's daemon is scraped on loopback
  # (job "vitals"); the desktop runs no monitoring stack and publishes the same
  # series through its node exporter textfile collector (job "node-desktop").
  # Both carry a host label, so each card selects its own host's series.
  mkVitalsMetrics = host: [
    {
      label = "Score";
      query = ''vitals_health_score{host="${host}",type="smoothed"}'';
      format = {
        type = "number";
        options.maximumFractionDigits = 0;
      };
    }
    {
      label = "Errors";
      query = ''vitals_issues{host="${host}",severity="error"}'';
      format.type = "number";
    }
    {
      label = "Warnings";
      query = ''vitals_issues{host="${host}",severity="warning"}'';
      format.type = "number";
    }
    {
      label = "Load";
      query = ''vitals_load_average{host="${host}"}'';
      format = {
        type = "number";
        options.maximumFractionDigits = 2;
      };
    }
  ];

  # One widget per host folds the resource view and the health view into a
  # single card: prometheusmetric renders at most four blocks, so the card
  # carries CPU and memory from the node_exporter gauges plus the composite
  # health score and error count from vitals. Disk, uptime, warnings and load
  # stay in Grafana, which charts the same series the card reads; the Score
  # block is relabelled "Health" so it reads self-describing next to the
  # gauges.
  hostVitalsMetrics = host: let
    hostMetrics = mkHostMetrics host;
    vitalsMetrics = mkVitalsMetrics host;
  in [
    (builtins.elemAt hostMetrics 0)
    (builtins.elemAt hostMetrics 1)
    (builtins.elemAt vitalsMetrics 0 // {label = "Health";})
    (builtins.elemAt vitalsMetrics 1)
  ];

  hostVitalsWidget = host: {
    type = "prometheusmetric";
    url = local hl.monitoring.prometheusPort;
    refreshInterval = 30000;
    metrics = hostVitalsMetrics host;
  };

  # Backup route cards. The age comes from the per-route stamp each unit
  # writes only when it exits 0 (modules/system/backup.nix), so it measures
  # the last *successful* run: a failed attempt leaves the previous stamp and
  # the card keeps aging. A route with no success yet has no series and reads
  # "-", which is the graceful state for a fresh route.
  backupAge = label: expr: {
    inherit label;
    query = "time() - ${expr}";
    format.type = "duration";
  };

  # node_systemd_unit_state exports one series per state, so summing the
  # failed series yields 0 for a healthy group rather than an empty vector.
  backupFailures = label: selector: {
    inherit label;
    query = ''sum(node_systemd_unit_state{${selector},state="failed"})'';
    format.type = "number";
  };

  # One card per mechanism instead of one per dataset: the widget renders at
  # most four values, and three cards cover every route with its own age.
  backupServices = lib.optionals (hl.backup.enable && hl.monitoring.enable) [
    {
      "ZFS backups" = {
        icon = "mdi-database-sync";
        description = "Last success · snapshots hourly, replicas 20:00";
        widget = {
          type = "prometheusmetric";
          url = local hl.monitoring.prometheusPort;
          refreshInterval = 60000;
          metrics = [
            # Scoped to this host: the desktop exports home/per too, and an
            # unscoped query would show its age (or a second series) here.
            (backupAge "Snapshots" ''backup_last_success_timestamp_seconds{host="${config.networking.hostName}",route="snapshots"}'')
            (backupAge "Data" ''backup_last_success_timestamp_seconds{host="${config.networking.hostName}",route="data"}'')
            (backupAge "Per" ''backup_last_success_timestamp_seconds{host="${config.networking.hostName}",route="per"}'')
            (backupAge "Home" ''backup_last_success_timestamp_seconds{host="${config.networking.hostName}",route="home"}'')
          ];
        };
      };
    }
    {
      "Service backups" = {
        icon = "mdi-database-arrow-down";
        description = "Last success · dumps 13:40, rustical 14:00, archive 14:10";
        widget = {
          type = "prometheusmetric";
          url = local hl.monitoring.prometheusPort;
          refreshInterval = 60000;
          metrics = [
            # min() reports the laggard: each database is its own route.
            (backupAge "Databases" ''min(backup_last_success_timestamp_seconds{host="${config.networking.hostName}",route=~"postgres-.*|rustical"})'')
            (backupAge "Zigbee" ''backup_last_success_timestamp_seconds{host="${config.networking.hostName}",route="zigbee"}'')
            (backupAge "Archive" ''backup_last_success_timestamp_seconds{host="${config.networking.hostName}",route="archive"}'')
            (backupAge "Off-site" ''min(backup_last_success_timestamp_seconds{host="desktop",route=~"archive-pull|vault-dr-pull"})'')
          ];
        };
      };
    }
    {
      "Backup failures" = {
        icon = "mdi-alert-circle-outline";
        description = "0 is healthy; ntfy names the failing unit";
        widget = {
          type = "prometheusmetric";
          url = local hl.monitoring.prometheusPort;
          refreshInterval = 60000;
          metrics = [
            (backupFailures "ZFS" ''host="${config.networking.hostName}",name=~"(sanoid|syncoid-.*)[.]service"'')
            (backupFailures "Services" ''host="${config.networking.hostName}",name=~"(postgresqlBackup-.*|zigbee2mqtt-db-backup|archive-app-sync|rustical-backup)[.]service"'')
            # Desktop series exist only while the PC is on, so this reads "-"
            # when it is off rather than claiming a failure.
            (backupFailures "Off-site" ''host="desktop",name=~"(archive-pull|vaultwarden-dr-pull|vaultwarden-dr-generate)[.]service"'')
          ];
        };
      };
    }
  ];

  # Build services YAML from enabled homelab services.
  #
  # One card per monitored host. The m920q's node_exporter answers on loopback
  # only and stands in for the host itself: if it stops answering, the
  # monitoring stack is blind, which is the condition this card reveals. The
  # desktop is a separate scrape job (an intentional power-off is not an
  # incident), so its card simply goes quiet when the PC sleeps.
  #
  # Remote wake for the gaming PC lives on the router, not here: Fritz!Box
  # Heimnetz → computer → "Computer starten" (or MyFRITZ!App when off-LAN).
  # The Moonlight app handles wake + presence on the LAN itself.
  # The Fritz!Box card under Router links there.
  #
  # Each card folds the resource gauges and the health view into one widget
  # (see hostVitalsMetrics); the deep-dive surface for both is the Grafana
  # dashboard charting the same series. m920q's card keeps a site monitor on
  # its node_exporter, whose silence would mean a blind monitoring stack,
  # while the desktop has none, because it is off most of the time and the
  # missing series already reads "-".
  infraServices = lib.optionals hl.monitoring.enable [
    {
      "M920q" = {
        icon = "mdi-server";
        href = svc "grafana" "/d/config-health";
        description = "Homelab server";
        siteMonitor = "${local hl.monitoring.nodeExporterPort}/metrics";
        widget = hostVitalsWidget config.networking.hostName;
      };
    }
    {
      "Desktop" = {
        icon = "mdi-desktop-tower";
        # No web UI runs on the gaming PC, and it is deliberately off most
        # of the time. A siteMonitor is a binary up/down dot that logs a
        # proxy error on every poll while it is off, and Homepage has no way
        # to show a neutral "off" state; the Prometheus widget below formats
        # a missing series as "-", so the card goes quiet instead of red.
        href = svc "grafana" "/d/config-health";
        description = "Gaming PC";
        widget = hostVitalsWidget "desktop";
      };
    }
    {
      # The m920q's three drives, each with the health signal its controller
      # exposes: the rpool NVMe and dpool SATA through the exporter's normal
      # path, the bpool USB SSD through sntasmedia. The blocks show remaining
      # endurance (life left), so a healthy drive reads 100%; the dashboard's
      # Wear used panel is the inverse. The backup pool's own state is covered
      # by the ZFS rules rather than repeated here.
      "M920q drives" = {
        icon = "mdi-harddisk";
        href = svc "grafana" "/d/drives";
        description = "NVMe, SATA, USB backup";
        widget = {
          type = "prometheusmetric";
          url = local hl.monitoring.prometheusPort;
          refreshInterval = 300000;
          metrics = [
            {
              # count() over an empty vector is empty, which Homepage renders
              # as "-"; the 0 * count fallback keeps that for an unreachable
              # exporter but shows 0 when the devices are present and none
              # have failed.
              label = "Failed";
              query = ''count(smartctl_device_smart_status{host="m920q"} == 0) or (0 * count(smartctl_device_smart_status{host="m920q"}))'';
              format.type = "number";
            }
            {
              label = "NVMe life";
              query = ''clamp_min(100 - max(smartctl_device_percentage_used{host="m920q",device=~"nvme-SAMSUNG.*"}), 0)'';
              format = {
                type = "number";
                suffix = "%";
                options.maximumFractionDigits = 0;
              };
            }
            {
              # Attribute 230 is normalized remaining life (100 = new), so the
              # card shows it directly.
              label = "SATA life";
              query = ''max(smartctl_device_attribute{host="m920q",device=~"ata-WD_Green.*",attribute_name="Media_Wearout_Indicator",attribute_value_type="value"})'';
              format = {
                type = "number";
                suffix = "%";
                options.maximumFractionDigits = 0;
              };
            }
            {
              # The USB bridge reports no ATA wear attribute; its NVMe health
              # log (percentage used) is exposed through the sntasmedia type,
              # inverted to life left.
              label = "USB life";
              query = ''clamp_min(100 - max(smartctl_device_percentage_used{host="m920q",device=~"usb-Micron_CT4000X10PROSSD9.*"}), 0)'';
              format = {
                type = "number";
                suffix = "%";
                options.maximumFractionDigits = 0;
              };
            }
          ];
        };
      };
    }
    {
      # The desktop's two internal NVMe drives and its SATA USB backup. It is
      # off most of the time, so every block reads "-" while it sleeps; each
      # life block is a separate drive, and the SanDisk's 233 indicator is
      # already normalized remaining life.
      "Desktop drives" = {
        icon = "mdi-harddisk";
        href = svc "grafana" "/d/drives";
        description = "root NVMe, games NVMe, USB backup";
        widget = {
          type = "prometheusmetric";
          url = local hl.monitoring.prometheusPort;
          refreshInterval = 300000;
          metrics = [
            {
              # Keep "-" while the PC is off: the fallback only yields 0 when
              # the exporter reports devices.
              label = "Failed";
              query = ''count(smartctl_device_smart_status{host="desktop"} == 0) or (0 * count(smartctl_device_smart_status{host="desktop"}))'';
              format.type = "number";
            }
            {
              label = "Root life";
              query = ''clamp_min(100 - max(smartctl_device_percentage_used{host="desktop",device=~"nvme-WD_BLACK_SN770.*"}), 0)'';
              format = {
                type = "number";
                suffix = "%";
                options.maximumFractionDigits = 0;
              };
            }
            {
              label = "Games life";
              query = ''clamp_min(100 - max(smartctl_device_percentage_used{host="desktop",device=~"nvme-WD_Blue_SN5000.*"}), 0)'';
              format = {
                type = "number";
                suffix = "%";
                options.maximumFractionDigits = 0;
              };
            }
            {
              label = "USB life";
              query = ''max(smartctl_device_attribute{host="desktop",device=~"usb-SanDisk_Extreme_SSD.*",attribute_name="Media_Wearout_Indicator",attribute_value_type="value"})'';
              format = {
                type = "number";
                suffix = "%";
                options.maximumFractionDigits = 0;
              };
            }
          ];
        };
      };
    }
  ];

  mediaServices =
    lib.optionals hl.immich.enable [
      {
        "Immich" = {
          icon = "immich.png";
          href = svc "photos" "";
          description = "Photo Management";
          siteMonitor = local hl.immich.port;
          # customapi rather than the immich widget: the builtin renders a
          # Users block (permanently 1 on this single-user instance) and a
          # Storage block fed from Immich's quota usage, which sums only
          # assets with libraryId IS NULL and so excludes the external
          # library that the photo and video counts include. Mapping only
          # the counts keeps the card meaningful; the sops key grants
          # exactly this endpoint.
          widget = {
            type = "customapi";
            url = "${local hl.immich.port}/api/server/statistics";
            refreshInterval = 30000;
            headers = {
              X-API-Key = "{{HOMEPAGE_VAR_IMMICH_API_KEY}}";
            };
            mappings = [
              {
                field = "photos";
                label = "Photos";
                format = "number";
              }
              {
                field = "videos";
                label = "Videos";
                format = "number";
              }
            ];
          };
        };
      }
    ]
    ++ lib.optionals hl.navidrome.enable [
      {
        "Navidrome" = {
          icon = "navidrome.png";
          # In the path layout the route keeps the prefix (mkKeepRoute) and
          # Navidrome runs with BaseURL=/navidrome; with a publicDomain it
          # owns music.<domain> and uses the empty base URL instead.
          href = svc "music" "";
          description = "Music Streaming";
          siteMonitor = local hl.navidrome.port;
          # Subsonic token auth: token = md5(password + salt) and Homepage
          # does no hashing, so the digest lives in sops while the salt
          # stays literal (useless on its own). BaseURL applies app-wide,
          # so loopback needs the /navidrome prefix as well.
          widget = {
            type = "navidrome";
            url = "${local hl.navidrome.port}/navidrome";
            user = "schausberger";
            token = "{{HOMEPAGE_VAR_NAVIDROME_TOKEN}}";
            salt = "hm2026nav";
          };
        };
      }
    ]
    ++ lib.optionals hl.jellyfin.enable [
      {
        "Jellyfin" = {
          icon = "jellyfin.png";
          # Served directly on the LAN/tailnet port. Jellyfin client apps
          # expect to be reached at the server root, so it is not path-routed
          # through Caddy like the other services.
          href = "http://192.168.178.2:${toString jellyfinPort}";
          description = "Movies & Series";
          siteMonitor = local jellyfinPort;
          # Widget v2: the docs map Jellyfin >= 12 (installed 12.x) to v2.
          widget = {
            type = "jellyfin";
            url = local jellyfinPort;
            key = "{{HOMEPAGE_VAR_JELLYFIN_API_KEY}}";
            version = 2;
          };
        };
      }
    ]
    ++ lib.optionals hl.calibreWeb.enable [
      {
        "Calibre-Web" = {
          icon = "calibre-web.png";
          # In the path layout the route strips the prefix but forwards
          # X-Script-Name, which Calibre-Web's ReverseProxyPrefixFix consumes
          # to generate URLs under /books; a publicDomain serves it at the
          # root of books.<domain> instead.
          href = svc "books" "";
          description = "Ebook Library";
          siteMonitor = local hl.calibreWeb.port;
        };
      }
    ];

  monitoringServices = lib.optionals hl.monitoring.enable [
    {
      "Grafana" = {
        icon = "grafana.png";
        href = svc "grafana" "";
        description = "Dashboards";
        # Root 301s to the https origin, which the plain-HTTP probe cannot
        # follow, so it reads as a synthesized 500; /api/health answers
        # 200 without a redirect hop.
        siteMonitor = "${local hl.monitoring.grafanaPort}/api/health";
        widget = {
          type = "grafana";
          version = 2;
          url = local hl.monitoring.grafanaPort;
          username = "admin";
          # Credentials never reach services.yaml: Homepage substitutes the
          # token from the environment file at config read time.
          password = "{{HOMEPAGE_VAR_GRAFANA_ADMIN_PASSWORD}}";
        };
      };
    }
    {
      "Prometheus" = {
        icon = "prometheus.png";
        # Prometheus binds 127.0.0.1 only (see monitoring.nix listenAddress),
        # so the UI is published through its own Tailscale Serve port like
        # Zellij and OpenCode; the probe and widget below stay on loopback
        # and are queried server-side from this host.
        href = "https://${hl.caddyProxy.tailnetDomain}:${toString hl.monitoring.prometheusHttpsPort}/";
        description = "Metrics";
        siteMonitor = "${local hl.monitoring.prometheusPort}/-/healthy";
        widget = {
          type = "prometheus";
          url = local hl.monitoring.prometheusPort;
        };
      };
    }
    # uid "logs" (monitoring.nix provisions the dashboard, which needs the Loki
    # datasource). Journald shipped from the fleet by Alloy. The probe is Loki's
    # readiness endpoint, so a dead store shows a red dot instead of a silently
    # empty dashboard. logging.nix is co-imported with this module, so the card
    # exists wherever the dashboard does.
    #
    # The widget reads Loki's own distributor counters from Prometheus (the
    # "loki" scrape job in monitoring.nix) because Homepage ships no Loki
    # widget. Every host pushes to this one Loki, so the figures are fleet-wide
    # ingest - which is what a log storm is; per-host attribution stays in the
    # Grafana dashboard. 15m rather than 1h: an hourly mean reacts too slowly to
    # a storm, and 5m over a 60s scrape is five samples of jitter.
    {
      "Logs" = {
        icon = "loki.png";
        href = svc "grafana" "/d/logs";
        siteMonitor = "${local hl.logging.lokiPort}/ready";
        widget = {
          type = "prometheusmetric";
          url = local hl.monitoring.prometheusPort;
          # Loki is scraped every 60s, so a faster refresh re-reads one sample.
          refreshInterval = 60000;
          metrics = [
            {
              label = "Lines/h";
              query = ''sum(rate(loki_distributor_lines_received_total[15m])) * 3600'';
              format = {
                type = "number";
                options.maximumFractionDigits = 0;
              };
            }
            {
              # Storm cost lands on the pool, so volume earns a row of its own.
              # `bytes` appends the unit and the suffix turns the total into a
              # rate without inventing a per-hour formatter.
              label = "Ingest";
              query = ''sum(rate(loki_distributor_bytes_received_total[15m])) * 3600'';
              format = {
                type = "bytes";
                suffix = "/h";
                options.maximumFractionDigits = 1;
              };
            }
          ];
        };
      };
    }
  ];

  networkServices = lib.optionals hl.adguardhome.enable [
    {
      "AdGuard Home" = {
        icon = "adguard-home.png";
        # In the path layout the href must carry a trailing slash: the admin
        # UI references its CSS/JS relatively, and at /adguard (no slash)
        # those resolve against the site root where the Immich catch-all
        # answers HTML instead of the bundle. On its own hostname the root
        # is already correct.
        href = svc "adguard" "";
        description = "DNS";
        siteMonitor = local hl.adguardhome.port;
        widget = {
          type = "adguard";
          url = local hl.adguardhome.port;
          username = "admin";
          password = "{{HOMEPAGE_VAR_ADGUARD_PASSWORD}}";
        };
      };
    }
  ];

  # Wall power: one card per configured Shelly plug plus the Power dashboard
  # that attributes the draw. The live plug value comes straight from the plug's
  # local RPC (a Prometheus round trip would add latency to a card whose whole
  # point is the instantaneous number), while the plug's own web UI is the card
  # target. wallPower.plugs is the single source of name and address, so no IP
  # is repeated here; the plug cards disappear while it is empty, the dashboard
  # link stays (its CPU/GPU panels fill from the node exporters).
  powerServices = lib.optionals hl.monitoring.enable (
    lib.mapAttrsToList (name: ip: {
      "${name}" = {
        icon = "mdi-power-plug";
        href = "http://${ip}/";
        description = "Wall power (Shelly plug)";
        # Homepage probes a siteMonitor with HEAD first. Every Shelly RPC path
        # answers HEAD with 405 plus an illegal 18-byte body, which Node's HTTP
        # parser rejects (HPE_CLOSED_CONNECTION), so an RPC target logged a
        # proxy error on each poll; an RPC path is not monitorable. The plug's
        # web UI root answers HEAD with a conformant 200, so it is the target.
        siteMonitor = "http://${ip}/";
        widget = {
          type = "customapi";
          url = "http://${ip}/rpc/Switch.GetStatus?id=0";
          # The plug's own meter: watts now, watt-hours since the meter last
          # reset, and mains voltage (a brown-out shows here before anything
          # else complains).
          refreshInterval = 15000;
          mappings = [
            {
              field = "apower";
              label = "Power";
              format = "float";
              suffix = " W";
            }
            {
              field = "aenergy.total";
              label = "Total";
              format = "float";
              suffix = " Wh";
            }
            {
              field = "voltage";
              label = "Voltage";
              format = "float";
              suffix = " V";
            }
          ];
        };
      };
    })
    hl.monitoring.wallPower.plugs
    ++ [
      {
        "Power" = {
          icon = "shelly.png";
          # uid "power" (monitoring.nix provisions the dashboard). Wall power at
          # the plugs plus the CPU/GPU panels that attribute it.
          href = svc "grafana" "/d/power";
          # The plug cards already show the instantaneous draw per machine, so
          # the roll-up is the one number they cannot: energy over a rolling
          # day, from the json exporter's counter. `increase` handles the
          # counter reset when a plug reboots.
          widget = {
            type = "prometheusmetric";
            url = local hl.monitoring.prometheusPort;
            refreshInterval = 60000;
            metrics = [
              {
                label = "24h";
                query = "sum(increase(wall_energy_wh_total[24h])) / 1000";
                format = {
                  type = "number";
                  suffix = " kWh";
                  options.maximumFractionDigits = 2;
                };
              }
            ];
          };
        };
      }
    ]
  );

  # Cloud band: the remaining Nextcloud app cards (Files, Tasks, Contacts)
  # stay until the Nextcloud retirement PR; the Calendar card already renders
  # RustiCal's exported personal calendar.
  #
  # The Tools tab is a stack of full-width bands: the System group runs
  # columns = 1, so each nested subgroup spans the page (a nested subgroup in a
  # row parent otherwise collapses into a single grid cell and crops its cards),
  # and each band lays its own cards out in a row.
  # Smart home: Home Assistant is the control surface for every integration
  # (Zigbee lights included, Samsung appliances via its SmartThings cloud
  # integration), and the Zigbee2MQTT frontend is where pairing happens. Both
  # are root-served Tailscale Serve UIs like the Terminal band.
  smartHomeServices =
    lib.optionals hl.smartHome.enable [
      {
        "Home Assistant" =
          {
            icon = "mdi-home-assistant";
            href = "https://${hl.caddyProxy.tailnetDomain}:${toString hl.smartHome.httpsPort}/";
            description = "Home automation";
            siteMonitor = local hl.smartHome.port;
          }
          // lib.optionalAttrs haValuesAvailable {
            # Counts, not entity states: one row per light would not fit and the
            # naming is not stable. The ratio renders as "2 / 4" because the
            # switch or light someone turns off should not read as a failure.
            widget = {
              type = "homeassistant";
              url = local hl.smartHome.port;
              key = "{{HOMEPAGE_VAR_HOMEASSISTANT_TOKEN}}";
              custom = [
                {
                  label = "People";
                  template = ''{{ states.person | selectattr("state", "equalto", "home") | list | length }} / {{ states.person | list | length }}'';
                }
                {
                  label = "Lights";
                  template = ''{{ states.light | selectattr("state", "equalto", "on") | list | length }}'';
                }
                {
                  label = "Switches";
                  template = ''{{ states.switch | selectattr("state", "equalto", "on") | list | length }}'';
                }
              ];
            };
          };
      }
    ]
    ++ lib.optionals (hl.smartHome.enable && hl.smartHome.coordinatorUrl != null) [
      {
        "Zigbee2MQTT" = {
          icon = "mdi-zigbee";
          href = "https://${hl.caddyProxy.tailnetDomain}:${toString hl.smartHome.frontendHttpsPort}/";
          description = "Mesh control";
          siteMonitor = local hl.smartHome.frontendPort;
        };
      }
    ];

  cloudServices =
    lib.optionals hl.nextcloud.enable [
      {
        "Files" = {
          icon = "nextcloud.png";
          href = svc "cloud" "/apps/files/";
          description = "File Sync";
          # Instance-level light and widget live on the primary card only;
          # repeating them per app card would show four identical probes.
          # Root 302s to https, which the plain-HTTP probe cannot follow
          # (it reads as a synthesized 500), so probe the loopback
          # endpoint blackbox already uses (monitoring.nix).
          siteMonitor = "${local hl.nextcloud.port}/status.php";
          # Loopback works because nextcloud.nix trusts 127.0.0.1 as a domain;
          # probing it there keeps the widget independent of Caddy. The widget
          # reads OCS serverinfo, which rejects login-password auth while TOTP
          # is enabled on the account, so it authenticates with the existing
          # Nextcloud app password kept for this card.
          widget = {
            type = "nextcloud";
            url = local hl.nextcloud.port;
            username = "admin";
            password = "{{HOMEPAGE_VAR_NEXTCLOUD_APP_PASSWORD}}";
            fields = ["activeusers" "numfiles" "freespace"];
          };
        };
      }
    ]
    ++ lib.optionals hl.rustical.enable [
      {
        "Calendar" = {
          # CSS hook for the weekend colour override in customCSS below.
          id = "calendar-card";
          icon = "mdi-calendar";
          href = svc "dav" "/frontend";
          description = "Events";
          # Homepage's calendar ical integration fetches the URL server-side
          # without credential support, and RustiCal has no anonymous share
          # endpoint. The homepage-calendar-export timer fetches RustiCal's
          # authenticated personal export with the app token and writes it to
          # /run/rustical-export/calendar.ics, which Caddy serves on the
          # dashboard origin; the dashboard itself is tailnet-only.
          widget = {
            type = "calendar";
            integrations = [
              {
                type = "ical";
                name = "Personal";
                url = svc "home" "/calendar.ics";
              }
            ];
          };
        };
      }
    ]
    ++ lib.optionals hl.nextcloud.enable [
      {
        "Tasks" = {
          icon = "mdi-clipboard-text";
          href = svc "cloud" "/apps/tasks/";
          description = "To-dos";
        };
      }
      {
        "Contacts" = {
          icon = "mdi-account-multiple";
          href = svc "cloud" "/apps/contacts/";
          description = "Address Book";
        };
      }
    ];
  terminalServices =
    lib.optionals hl.zellijWeb.enable [
      {
        "Zellij Web" = {
          icon = "zellij.png";
          # Tailscale Serve endpoint (TLS, tailnet-only). The server binds
          # loopback only, so the LAN IP is unreachable.
          href = "https://${hl.zellijWeb.tailnetDomain}:${toString hl.zellijWeb.httpsPort}";
          description = "Terminal";
          siteMonitor = local hl.zellijWeb.port;
        };
      }
    ]
    ++ lib.optionals hl.opencodeWeb.enable [
      {
        "OpenCode" = {
          icon = "opencode.png";
          href = "https://${hl.opencodeWeb.tailnetDomain}:${toString hl.opencodeWeb.httpsPort}";
          description = "AI Agent";
          siteMonitor = local hl.opencodeWeb.port;
        };
      }
    ];
  utilityServices =
    lib.optionals hl.vaultwarden.enable [
      {
        "Vaultwarden" = {
          # mdi-* via iconify, same family as the Infra/Access cards; the
          # .png names elsewhere have no local config icons/ dir and fall
          # back to the dashboard-icons CDN, which serves all of them.
          icon = "mdi-key-variant";
          href = "https://${hl.caddyProxy.tailnetDomain}:${toString hl.vaultwarden.httpsPort}";
          description = "Password Manager";
          # /alive is unauthenticated liveness; the probe hits the Rocket
          # loopback port, not the Serve front.
          siteMonitor = "${local config.services.vaultwarden.config.ROCKET_PORT}/alive";
        };
      }
    ]
    ++ lib.optionals hl.rustical.enable [
      {
        "RustiCal" = {
          icon = "mdi-calendar";
          # Host-only public vhost; the frontend is the token/collection UI.
          href = svc "dav" "/frontend";
          description = "Calendar & Contacts";
          # /ping is RustiCal's unauthenticated liveness endpoint (returns
          # "Pong!"); the probe hits the loopback port, not Caddy.
          siteMonitor = "${local hl.rustical.port}/ping";
        };
      }
    ]
    ++ lib.optionals hl.ntfy.enable [
      {
        "ntfy.sh" = {
          icon = "ntfy.png";
          href = "http://192.168.178.2:${toString ntfyPort}";
          description = "Push Notifications";
          siteMonitor = local ntfyPort;
          # auth-default-access is read-write, so the topic needs no
          # credentials for the widget to read the latest alert.
          widget = {
            type = "ntfy";
            url = local ntfyPort;
            topic = "homelab-alerts";
          };
        };
      }
    ];
  # Config Health describes the host's health, so it sits in the Nix band next
  # to the repository card. The vulnerability card joins it only when the scan
  # service is enabled: its metrics come from the running closure, not from
  # the configuration.
  vulnerabilityScanEnabled =
    (config.services.nixpkgsVulnerabilityScan.enable or false) && hl.monitoring.enable;
  vulnerabilityMetrics = [
    {
      label = "Critical";
      query = ''nixpkgs_vulnerabilities_cves{severity="critical",host="${config.networking.hostName}"}'';
      format.type = "number";
    }
    {
      label = "High";
      query = ''nixpkgs_vulnerabilities_cves{severity="high",host="${config.networking.hostName}"}'';
      format.type = "number";
    }
    {
      label = "Direct pkgs";
      query = ''nixpkgs_vulnerabilities_direct_packages{host="${config.networking.hostName}"}'';
      format.type = "number";
    }
    {
      label = "Scanned";
      query = ''time() - nixpkgs_vulnerabilities_last_success_timestamp_seconds{host="${config.networking.hostName}"}'';
      format.type = "duration";
    }
  ];
  nixServices =
    codeServices
    ++ lib.optionals hl.monitoring.enable [
      {
        "Config Health" = {
          icon = "nixos.png";
          # uid "config-health" (monitoring.nix provisions the dashboard). Shows
          # the vitals host health score and the current comin deployment.
          href = svc "grafana" "/d/config-health";
          # Three comin gauges no other surface shows: a pending reboot after
          # a kernel or initrd change, a suspended daemon (deployments stop but
          # nothing fails), and the age of the healthcheck that the stale-alert
          # would page on. The two flags come from the comin exporter; the age
          # is the healthcheck's textfile metric, read through the node job.
          widget = {
            type = "prometheusmetric";
            url = local hl.monitoring.prometheusPort;
            refreshInterval = 60000;
            metrics = [
              {
                label = "Reboot needed";
                query = "comin_need_to_reboot";
                format.type = "number";
              }
              {
                label = "Suspended";
                query = "comin_is_suspended";
                format.type = "number";
              }
              {
                label = "Checked";
                query = "time() - comin_health_last_check_timestamp_seconds";
                format.type = "duration";
              }
            ];
          };
        };
      }
    ]
    ++ lib.optionals vulnerabilityScanEnabled [
      {
        "Vulnerabilities" = {
          icon = "mdi-shield-alert";
          # The tracker is the source of truth; the card carries the counts for
          # the running closure. Per-package detail lives in the scan's JSON
          # report under /var/lib/nixpkgs-vulnerability-scan/vulnerabilities.json.
          href = "https://tracker.security.nixos.org/issues?state=open";
          description = "Running closure vs. Nixpkgs security tracker";
          widget = {
            type = "prometheusmetric";
            url = local hl.monitoring.prometheusPort;
            refreshInterval = 300000;
            metrics = vulnerabilityMetrics;
          };
        };
      }
    ];
  nixBandColumns =
    if nixServices == []
    then 1
    else builtins.length nixServices;
  systemServices =
    lib.optionals (cloudServices != []) [{"Cloud" = cloudServices;}]
    ++ lib.optionals (terminalServices != []) [{"Terminal" = terminalServices;}]
    ++ lib.optionals (utilityServices != []) [{"Utilities" = utilityServices;}]
    ++ lib.optionals (mediaServices != []) [{"Media" = mediaServices;}]
    ++ lib.optionals (smartHomeServices != []) [{"Smart home" = smartHomeServices;}]
    ++ lib.optionals (makerServices != []) [{"Maker" = makerServices;}]
    ++ lib.optionals (nixServices != []) [{"Nix" = nixServices;}]
    ++ lib.optionals (healthServices != []) [{"Health" = healthServices;}];

  # Access: every path to the machine and its management engine. The router is
  # the same FRITZ!Box over LAN and AVM cloud; AMT is the out-of-band fallback
  # from two vantages; Tailscale is the tailnet admin console for route and
  # DNS recovery. Convenience links only: the dashboard runs on the m920q
  # itself, so with the host down these vanish and the phone's saved AMT URL
  # (the IPv4 WAN endpoint) is the authoritative path. Power control is
  # deliberately not a card - the HTTP relay was removed on purpose and the
  # phone issues "ssh m920q desktop-power on|off|status" from a termux widget
  # instead.
  accessServices = [
    {
      # Router: the same FRITZ!Box reached two ways - the LAN address, and the
      # AVM cloud fallback for when only an internet link is available.
      "Router" = [
        {
          "Fritz!Box" = {
            icon = "fritzbox.png";
            href = "http://192.168.178.1";
            description = "Router (LAN)";
            siteMonitor = "http://192.168.178.1";
            # No credentials: the widget reads AVM's status interface, which
            # needs "allow access for applications" plus UPnP status
            # transmission in the router's network settings. http stays on
            # purpose - the TLS handshake against this router is slow.
            widget = {
              type = "fritzbox";
              url = "http://192.168.178.1";
            };
          };
        }
        {
          "MyFRITZ!" = {
            icon = "mdi-cloud";
            # Off-LAN fallback for the LAN address above: the Fritz!Box is only
            # a 192.168.178.x address, which needs the subnet route, while
            # MyFRITZ!Net works from any network with just an internet link.
            href = "https://myfritz.net/";
            description = "Router (cloud)";
          };
        }
        {
          "Fritz!Exporter" =
            {
              icon = "fritzbox.png";
              # uid "hn51eUggz" (monitoring.nix provisions the fritz dashboard).
              # The router's own metrics belong with the router, not Monitoring.
              href = svc "grafana" "/d/hn51eUggz";
            }
            // lib.optionalAttrs (hl.monitoring.enable && hl.monitoring.fritzbox.enable) {
              # The one router value without a home: AVM's update flag (1 = a
              # firmware update is waiting). Uptime and throughput stay on the
              # Fritz!Box card and the dashboard.
              widget = {
                type = "prometheusmetric";
                url = local hl.monitoring.prometheusPort;
                # Firmware checks happen upstream on the router's own schedule.
                refreshInterval = 3600000;
                metrics = [
                  {
                    label = "Update";
                    query = "fritz_update_available";
                    format.type = "number";
                  }
                ];
              };
            };
        }
      ];
    }
    {
      # AMT: the ME's management UI is reachable over the FRITZ!Box WireGuard
      # VPN or the home LAN; the public WAN DNAT is gone. The UI offers no
      # console: SOL and KVM need a redirection client (the amtterm-m920q
      # function, TLS on 16995), so no card can launch them.
      "AMT" = [
        {
          "LAN" = {
            icon = "mdi-chip";
            # HTTPS on the LAN endpoint: the ME answers 16993 on the wire.
            # Its legacy renegotiation is one browsers still allow.
            href = "https://192.168.178.10:16993";
            description = "Intel AMT via FRITZ!Box WireGuard or the home LAN";
          };
        }
      ];
    }
    {
      "Tailscale" = {
        icon = "tailscale.png";
        href = "https://login.tailscale.com/login?next_url=%2Fadmin%2Fmachines%3Frefreshed%3Dtrue";
        description = "Tailnet admin console";
      };
    }
  ];

  # Personal health data, not infrastructure: the Garmin pipeline feeds sleep,
  # stress, body battery, heart rate and activity metrics into InfluxDB and its
  # Grafana dashboard. Folded into the Tools tab's health cluster.
  healthServices = lib.optionals hl.garmin.enable [
    {
      "Garmin Stats" = {
        icon = "garmin.png";
        # uid "garmin-stats" (monitoring.nix provisions the dashboard).
        href = svc "grafana" "/d/garmin-stats";
        description = "Sleep, stress, heart rate, steps";
      };
    }
  ];

  # Maker band: the MK3S+ is attached to this host over USB and controlled
  # through OctoPrint (system/homelab/octoprint.nix). The card opens the
  # Tailscale Serve UI; the probes poll the loopback API because Homepage
  # runs on this host, so they stay independent of Caddy and the tailnet.
  #
  # Widget set per the REST docs' status codes:
  #   - /api/job is always 200 and carries the connection-independent state
  #     text ("Offline" before Connect), the progress and the file name, so
  #     its fields read in every printer state.
  #   - /api/connection is always 200; the Link field (Closed / Operational)
  #     decodes why the temperature tile on the right is empty or blank.
  #   - /api/printer is the only source of nozzle/bed temperatures and
  #     returns 409 until the printer is operational (OctoPrint connected),
  #     so its tile shows Homepage's error state until the first Connect;
  #     serial.autoconnect stays off by design, hence that state at every
  #     service restart.
  # The customapi handler carries arbitrary headers, so all three probes
  # authenticate with the global API key OctoPrint validates without a user
  # session. The key is injected into OctoPrint's config and Homepage's
  # environment from the same sops secret; the printer account remains for
  # Home Assistant and manual UI logins.
  makerServices = lib.optionals hl.octoprint.enable [
    {
      "Prusa MK3S+" = {
        icon = "octoprint.png";
        href = "https://${hl.caddyProxy.tailnetDomain}:${toString hl.octoprint.httpsPort}";
        description = "3D Printing";
        siteMonitor = local hl.octoprint.port;
        widgets = [
          {
            type = "customapi";
            url = "${local hl.octoprint.port}/api/job";
            refreshInterval = 15000;
            headers = {
              "X-Api-Key" = "{{HOMEPAGE_VAR_OCTOPRINT_API_KEY}}";
            };
            mappings = [
              {
                field = "state";
                label = "State";
              }
              {
                field = "progress.completion";
                label = "Print";
              }
              {
                field = "job.file.name";
                label = "File";
              }
            ];
          }
          {
            type = "customapi";
            url = "${local hl.octoprint.port}/api/connection";
            refreshInterval = 15000;
            headers = {
              "X-Api-Key" = "{{HOMEPAGE_VAR_OCTOPRINT_API_KEY}}";
            };
            mappings = [
              {
                field = "current.state";
                label = "Link";
              }
            ];
          }
          {
            type = "customapi";
            url = "${local hl.octoprint.port}/api/printer";
            refreshInterval = 15000;
            headers = {
              "X-Api-Key" = "{{HOMEPAGE_VAR_OCTOPRINT_API_KEY}}";
            };
            mappings = [
              {
                field = "temperature.tool0.actual";
                label = "Tool";
              }
              {
                field = "temperature.bed.actual";
                label = "Bed";
              }
            ];
          }
        ];
      };
    }
  ];

  # The configuration repository itself. Homepage ships no GitHub widget (only
  # Gitea/GitLab), so this drives customapi against the REST API: the latest
  # Actions run on main plus the open pull request and issue counts. The counts
  # come from the search API because repos.open_issues_count folds pull
  # requests into issues. Unauthenticated GitHub is capped at 60 requests/hour
  # per IP, below what a polling widget needs, hence the sops token.
  codeServices = lib.optionals (cfg.enable && githubAvailable) [
    {
      "NixOS Repo" = {
        icon = "si-github";
        href = "https://github.com/FelixSchausberger/nixos";
        description = "Configuration repository";
        widgets = [
          {
            type = "customapi";
            # Freshness of the fleet base: the daily lock-update workflow
            # gates every deployment, so the last success is the number this
            # card leads with; relativeDate renders "n days ago". The
            # README badge carries the red/green side; the staleness
            # watchdog alerts on drift.
            url = "https://api.github.com/repos/FelixSchausberger/nixos/actions/workflows/daily-updates.yml/runs?per_page=1&status=success";
            refreshInterval = 300000;
            headers = githubHeaders;
            mappings = [
              {
                field = "workflow_runs.0.created_at";
                label = "Last update";
                format = "relativeDate";
              }
            ];
          }
          {
            type = "customapi";
            url = "https://api.github.com/repos/FelixSchausberger/nixos/actions/workflows/ci.yml/runs?per_page=1&branch=main";
            refreshInterval = 300000;
            headers = githubHeaders;
            mappings = [
              {
                field = "workflow_runs.0.conclusion";
                label = "CI";
                # A run in progress has a null conclusion; "pending" keeps the
                # card readable instead of showing an empty field.
                remap = [
                  {
                    value = "success";
                    to = "passing";
                  }
                  {
                    value = "failure";
                    to = "failing";
                  }
                  {
                    any = true;
                    to = "pending";
                  }
                ];
              }
            ];
          }
          {
            type = "customapi";
            url = "https://api.github.com/search/issues?q=repo:FelixSchausberger/nixos+is:pr+is:open";
            refreshInterval = 300000;
            headers = githubHeaders;
            mappings = [
              {
                field = "total_count";
                label = "Open PRs";
                format = "number";
              }
            ];
          }
          {
            type = "customapi";
            url = "https://api.github.com/search/issues?q=repo:FelixSchausberger/nixos+is:issue+is:open";
            refreshInterval = 300000;
            headers = githubHeaders;
            mappings = [
              {
                field = "total_count";
                label = "Open issues";
                format = "number";
              }
            ];
          }
        ];
      };
    }
  ];

  allServices =
    lib.optionals (accessServices != []) [{"Access" = accessServices;}]
    ++ lib.optionals (infraServices != []) [{"Infrastructure" = infraServices;}]
    ++ lib.optionals (backupServices != []) [{"Backups" = backupServices;}]
    ++ lib.optionals (powerServices != []) [{"Power" = powerServices;}]
    ++ lib.optionals (monitoringServices != []) [{"Monitoring" = monitoringServices;}]
    ++ lib.optionals (networkServices != []) [{"Network" = networkServices;}]
    ++ lib.optionals (systemServices != []) [{"System" = systemServices;}];

  # Group arrangement: one tab per concern, horizontal rows inside a tab. Tab
  # names are the only navigation on the page, so a group without a tab would
  # surface on every one of them - each entry below is assigned.
  #
  # The default tab is the first key of the rendered layout, and the YAML
  # generator sorts keys alphabetically, so the first tab is whichever group
  # name sorts first - not the first entry here. "Access" is named to sort
  # ahead of every other group and carry the Home tab; keep that property when
  # adding or renaming groups, or the dashboard opens on the wrong tab.
  groupLayout = {
    Access = {
      tab = "Home";
      icon = "mdi-lifebuoy";
      # Router: LAN and cloud paths to the same FRITZ!Box.
      Router = {
        icon = "fritzbox.png";
      };
      # AMT: WAN and LAN paths to the management UI.
      AMT = {
        icon = "mdi-chip";
      };
    };
    Infrastructure = {
      tab = "Home";
      icon = "mdi-server";
      style = "row";
      columns = 4;
    };
    Backups = {
      tab = "Home";
      icon = "mdi-backup-restore";
      style = "row";
      columns = 3;
    };
    Power = {
      tab = "Home";
      icon = "mdi-power-plug";
      style = "row";
      columns = 3;
    };
    Monitoring = {
      tab = "Home";
      icon = "mdi-chart-line";
      style = "row";
      columns = 4;
    };
    Network = {
      tab = "Home";
      icon = "mdi-lan-connect";
      style = "row";
      columns = 3;
    };
    System = {
      tab = "Tools";
      icon = "mdi-cog";
      style = "row";
      # columns = 1 makes each nested band span the page instead of collapsing
      # into a single grid cell; the bands lay their own cards out in a row.
      columns = 1;
      Cloud = {
        style = "row";
        columns = 4;
      };
      Terminal = {
        style = "row";
        columns = 2;
      };
      Utilities = {
        style = "row";
        columns = 2;
      };
      Media = {
        style = "row";
        columns = 3;
      };
      "Smart home" = {
        style = "row";
        columns = 2;
      };
      Maker = {
        style = "row";
        columns = 1;
      };
      Nix = {
        style = "row";
        columns = nixBandColumns;
      };
      Health = {
        style = "row";
        columns = 3;
      };
    };
  };
  # Layout keys are intersected with the groups actually rendered. Services
  # without a layout entry self-filter upstream, but the tab bar is built from
  # the raw layout keys, so a key for a disabled group would leave an empty tab
  # behind and shift the default tab (the first one alphabetically).
  groupNames = map (group: builtins.head (builtins.attrNames group)) allServices;
  layout = lib.filterAttrs (name: _: builtins.elem name groupNames) groupLayout;

  # Widget credentials reach Homepage as environment variables, never as YAML
  # values in the store: services.yaml carries {{HOMEPAGE_VAR_*}} tokens that
  # Homepage substitutes when it reads the file. A placeholder only exists for
  # a declared secret, so every entry is gated on the service that declares it
  # and an unused service contributes nothing instead of a dangling token.
  widgetEnv = lib.concatStringsSep "\n" (
    lib.optional hl.monitoring.enable "HOMEPAGE_VAR_GRAFANA_ADMIN_PASSWORD=${config.sops.placeholder."grafana/admin-password"}"
    ++ lib.optional hl.adguardhome.enable "HOMEPAGE_VAR_ADGUARD_PASSWORD=${config.sops.placeholder."adguard/password"}"
    ++ lib.optional hl.nextcloud.enable "HOMEPAGE_VAR_NEXTCLOUD_APP_PASSWORD=${config.sops.placeholder."nextcloud/calendar-app-password"}"
    ++ lib.optional hl.immich.enable "HOMEPAGE_VAR_IMMICH_API_KEY=${config.sops.placeholder."immich/homepage-api-key"}"
    ++ lib.optional hl.jellyfin.enable "HOMEPAGE_VAR_JELLYFIN_API_KEY=${config.sops.placeholder."jellyfin/api-key"}"
    ++ lib.optional hl.navidrome.enable "HOMEPAGE_VAR_NAVIDROME_TOKEN=${config.sops.placeholder."navidrome/token"}"
    ++ lib.optional (cfg.enable && githubAvailable) "HOMEPAGE_VAR_GITHUB_TOKEN=${config.sops.placeholder."github/token"}"
    ++ lib.optional hl.octoprint.enable "HOMEPAGE_VAR_OCTOPRINT_API_KEY=${config.sops.placeholder."octoprint/api-key"}"
    ++ lib.optional haValuesAvailable "HOMEPAGE_VAR_HOMEASSISTANT_TOKEN=${config.sops.placeholder."homeassistant/token"}"
  );
in {
  options.modules.system.homelab.homepage = {
    enable = lib.mkEnableOption "Homepage dashboard — live service status overview";
    port = lib.mkOption {
      type = lib.types.port;
      default = inputs.self.lib.homelabPorts.homepage;
      description = "Homepage dashboard HTTP port";
    };
    httpsPort = lib.mkOption {
      type = lib.types.port;
      default = 8445;
      description = "Tailscale Serve HTTPS port terminating TLS for the Homepage dashboard";
    };
    backgroundWallpaper = lib.mkOption {
      type = lib.types.str;
      default = inputs.self.lib.wallpapers.default;
      defaultText = lib.literalExpression "inputs.self.lib.wallpapers.default";
      description = ''
        Static fallback wallpaper, by name in lib/wallpapers.nix. Used only
        when backgroundWallpaperDir is null; the *_blurred overview variant is
        never used for the dashboard.
      '';
    };
    backgroundWallpaperDir = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "/per/mnt/data/media/pictures/wallpapers";
      description = ''
        Directory containing current.jpg, the live wallpaper published by the
        awww rotation (wallpapers.publish). When set, the dashboard follows
        that file instead of the static backgroundWallpaper.
      '';
    };
  };

  config = mkIf cfg.enable {
    assertions = [
      {
        assertion =
          cfg.httpsPort
          != hl.zellijWeb.httpsPort
          && cfg.httpsPort != hl.opencodeWeb.httpsPort
          && cfg.httpsPort != hl.monitoring.prometheusHttpsPort;
        message = "modules.system.homelab.homepage.httpsPort must differ from the zellij-web, opencode-web and Prometheus Tailscale Serve ports";
      }
    ];

    # The upstream NixOS module sets DynamicUser=true, which creates a
    # private-namespace bind mount at /var/lib/homepage-dashboard. This
    # conflicts with impermanence's bind mount at that path and the
    # transient uid it creates cannot write to directories it doesn't own.
    # A static user sidesteps both problems, matching the pattern used by
    # adguardhome.nix.
    users.users.homepage-dashboard = {
      isSystemUser = true;
      group = "homepage-dashboard";
    };
    users.groups.homepage-dashboard = {};

    systemd.services.homepage-dashboard = {
      # The widget credential file is planted by the sops activation script,
      # which completes before any unit starts, so the EnvironmentFile is in
      # place without an explicit ordering.
      serviceConfig = {
        DynamicUser = lib.mkForce false;
        User = lib.mkForce "homepage-dashboard";
        Group = lib.mkForce "homepage-dashboard";
      };
      # Homepage reads both YAML files once at startup. environment.etc only
      # rewrites them, so without these triggers a dashboard edit stays
      # invisible until the next restart; settings.yaml carries the
      # background URL and needs the same watch as services.yaml.
      restartTriggers = [
        config.environment.etc."homepage-dashboard/services.yaml".source
        config.environment.etc."homepage-dashboard/settings.yaml".source
      ];
    };

    # The dashboard must be served from the origin root: its Next.js build
    # emits root-absolute /_next and /api URLs (the package carries no
    # basePath), so a path-stripping Caddy prefix loads a page whose assets
    # and API calls land on the Immich catch-all instead. With a publicDomain
    # Caddy serves it at the root of home.<domain>; without one it keeps its
    # own Tailscale Serve port, which terminates TLS with the node
    # certificate: https://<tailnetDomain>:<httpsPort>/. The gate mirrors
    # allowedHosts below: caddyProxy.tailnetDomain is the only tailnet name
    # this module knows, so without it there is nothing to serve on.
    systemd.services.tailscale-serve-homepage = mkIf hl.caddyProxy.enable (tailscaleServe {
      name = "tailscale-serve-homepage";
      description = "Expose Homepage dashboard via Tailscale Serve";
      inherit (cfg) httpsPort;
      upstreamPort = cfg.port;
      after = ["homepage-dashboard.service"];
      wants = ["homepage-dashboard.service"];
    });

    sops.templates."homepage/env" = {
      content = widgetEnv;
      path = "/run/secrets/homepage/env";
      owner = "homepage-dashboard";
      mode = "0400";
      # Homepage reads HOMEPAGE_VAR_* once per process (memory-cached) and
      # the nixpkgs unit carries no restart trigger, so without this a new or
      # rotated variable reaches the dashboard only after an unrelated
      # restart; sops-nix restarts the unit when the rendered env changes.
      restartUnits = ["homepage-dashboard.service"];
    };

    services.homepage-dashboard = {
      enable = true;
      listenPort = cfg.port;
      environmentFiles = [config.sops.templates."homepage/env".path];
      # Tailnet clients arrive through the Tailscale Serve port, which
      # forwards the original Host header with or without the listener port
      # depending on version; without an exact match every tailnet request
      # fails with HTTP 400 "Host validation failed" while localhost still
      # works. Local entries preserve direct loopback checks.
      allowedHosts = lib.concatStringsSep "," (
        lib.optionals hl.caddyProxy.enable [
          hl.caddyProxy.tailnetDomain
          "${hl.caddyProxy.tailnetDomain}:${toString cfg.httpsPort}"
        ]
        ++ lib.optionals (hl.caddyProxy.publicDomain != null) [
          "home.${hl.caddyProxy.publicDomain}"
        ]
        ++ [
          "localhost:${toString cfg.port}"
          "127.0.0.1:${toString cfg.port}"
        ]
      );
      services = allServices;
      # No `bookmarks` attribute: the module default is an empty list, and the
      # previous Quick Links group duplicated the Grafana and Nextcloud
      # service cards outright.
      # Header contents: clock, weather and search, all right-aligned. Host
      # gauges moved into the Infrastructure cards (PrometheusMetric), so
      # nothing here reads /proc and the service keeps the upstream
      # ProtectiveProcSubset=pid hardening.
      widgets = [
        {
          datetime = {
            text_size = "xl";
            # English UI, German regional format, 24h clock.
            locale = "de";
            format = {
              dateStyle = "short";
              timeStyle = "short";
              hourCycle = "h23";
            };
          };
        }
        {
          openmeteo = {
            label = "Vienna";
            latitude = 48.2082;
            longitude = 16.3738;
            timezone = "Europe/Vienna";
            units = "metric";
            cache = 10;
          };
        }
        {
          search = {
            provider = ["duckduckgo" "google"];
            target = "_blank";
            showSearchSuggestions = true;
          };
        }
      ];
      settings = {
        title = "Homelab";
        description = "m920q homelab dashboard";
        theme = "dark";
        color = "slate";
        # Boxed wraps the widget strip in one translucent panel that picks up
        # the card blur below, so the widgets read as glass like the service
        # cards rather than floating on the background.
        headerStyle = "boxed";
        inherit layout;
        # Response times render as a plain green/red dot so status reads at a
        # glance next to the widget blocks.
        statusStyle = "dot";
        # Cards get equal height per row and the page spans the window.
        # maxGroupColumns stays unset: it only applies to style: columns
        # groups, and every group on this page is style: row.
        useEqualHeights = true;
        fullWidth = true;
        # Glass cards over the wallpaper background below. `lg` keeps the
        # backdrop soft without the heavy smear `xl` gives; the slate surface in
        # customCSS is deliberately half-transparent so the wallpaper still
        # reads through the glass.
        cardBlur = "lg";
        # A powered-off host leaves its PrometheusMetric blocks empty; hide the
        # fetch-error text so that reads as "no data", not a broken widget.
        hideErrors = true;
        # Tailnet-only dashboard: keep crawlers out of it.
        disableIndexing = true;
        # The version/update footer is noise on a private dashboard.
        hideVersion = true;
        # Wallpaper served by the caddy proxy. With backgroundWallpaperDir set,
        # the rotation publishes current.jpg there on every change; otherwise
        # the static file from modules/home/wallpapers is used. `opacity` is
        # the image's share, so 55 paints a 45% theme-colour scrim over it:
        # enough to calm a busy photo without hiding it. No backdrop blur or
        # brightness here; those soften the whole wallpaper, not just the busy
        # parts, and the card glass already blurs its own backdrop.
        background = {
          image =
            if cfg.backgroundWallpaperDir != null
            then "${wallpaperOrigin}/bg/current.jpg"
            else "${wallpaperOrigin}/bg/${backgroundFile}";
          opacity = 55;
        };
        target = "_blank";
        quicklaunch = {
          searchDescriptions = true;
          provider = "duckduckgo";
        };
      };
      # Fallback for the wallpaper: if the caddy route is unreachable the
      # theme-colour overlay above this sits on the gradient instead of the
      # image. The global stylesheet paints a flat background-color on html
      # and body, hence !important.
      customCSS = ''
        html, body {
          background: linear-gradient(160deg, #0f172a 0%, #1e293b 45%, #0f172a 100%) !important;
          background-attachment: fixed;
        }

        /* Homepage's dark cards are only a 5% white tint over the wallpaper;
           that is too thin for text, but a nearly opaque card kills the glass.
           Just under half-transparent slate is the balance: the blurred
           wallpaper still reads through, the text has a stable surface. */
        html.dark .service-card {
          background-color: rgb(15 23 42 / 0.45) !important;
          box-shadow: none !important;
        }

        /* The widget strip and tab bar carry smaller text; a little more
           surface keeps them legible without matching the cards exactly. */
        html.dark #information-widgets,
        html.dark #myTab {
          background-color: rgb(15 23 42 / 0.5) !important;
        }

        html.dark .service-card:hover {
          background-color: rgb(30 41 59 / 0.55) !important;
        }

        /* Group headings (AMT, Backups, Infrastructure, ...) sit directly on
           the wallpaper, unlike the cards. Wrap only the title text in a small
           frosted pill (2px backdrop blur plus a translucent slate surface);
           the icon and the rest of the row stay on the sharp wallpaper. */
        html.dark .service-group-name {
          background-color: rgb(15 23 42 / 0.38);
          border-radius: 0.375rem;
          padding: 0.125rem 0.5rem;
          -webkit-backdrop-filter: blur(2px);
          backdrop-filter: blur(2px);
          text-shadow:
            0 1px 2px rgb(0 0 0 / 0.9),
            0 2px 10px rgb(0 0 0 / 0.6);
        }

        html.dark .service-group-icon,
        html.dark .services-group button.group > svg {
          filter: drop-shadow(0 1px 3px rgb(0 0 0 / 0.85));
        }

        /* The opacity scrim is uniform; a soft vignette pulls the edges down
           so the eye lands on the centre without dimming it further. */
        #background::after {
          content: "";
          position: fixed;
          inset: 0;
          pointer-events: none;
          background: radial-gradient(
            ellipse at center,
            transparent 35%,
            rgb(2 6 23 / 0.3) 100%
          );
        }

        /* Weekend day numbers in the Calendar card. monthly.jsx hardcodes
           text-red-500 and has no weekend colour option, so the override is
           CSS. The compound selector outranks the plain class for weekend
           days of the neighbouring month, which carry both classes. */
        #calendar-card .text-red-500 {
          color: #f59e0b;
        }
        #calendar-card .text-red-500.text-red-500\/40 {
          color: rgb(245 158 11 / 40%);
        }
      '';
    };

    networking.firewall.allowedTCPPorts = mkIf (!hl.caddyProxy.enable) [
      cfg.port
    ];

    # The calendar widget reads the exported ICS through Caddy; this timer
    # keeps that file in step with RustiCal. The app token is declared in
    # modules/system/homelab/rustical.nix.
    systemd.tmpfiles.rules = lib.mkIf hl.rustical.enable [
      "d /run/rustical-export 0755 homepage-dashboard homepage-dashboard -"
    ];
    sops.templates."homepage-calendar-export/env" = lib.mkIf hl.rustical.enable {
      content = ''
        RUSTICAL_TOKEN=${config.sops.placeholder."rustical/app-token"}
      '';
      owner = "homepage-dashboard";
      path = "/run/secrets/homepage-calendar-export/env";
      mode = "0400";
    };
    systemd.services.homepage-calendar-export = lib.mkIf hl.rustical.enable {
      description = "Export the RustiCal personal calendar for the Homepage widget";
      after = ["rustical.service"];
      wants = ["rustical.service"];
      unitConfig = {
        # The 5-minute timer contributes six starts per half-hour window, so
        # the burst must clear that or every sixth scheduled run fails with
        # start-limit-hit. Twelve leaves six attempts for a switch or slow
        # boot, while a persistent 30s restart loop still exhausts the budget
        # in minutes and leaves the unit failed instead of hiding the fault.
        StartLimitBurst = 12;
        StartLimitIntervalSec = 1800;
      };
      serviceConfig = {
        Type = "oneshot";
        User = "homepage-dashboard";
        Group = "homepage-dashboard";
        EnvironmentFile = config.sops.templates."homepage-calendar-export/env".path;
        Restart = "on-failure";
        RestartSec = "30s";
      };
      script = "exec ${calendarExportScript}/bin/homepage-calendar-export";
    };
    systemd.timers.homepage-calendar-export = lib.mkIf hl.rustical.enable {
      description = "Periodic RustiCal calendar export for Homepage";
      wantedBy = ["timers.target"];
      timerConfig = {
        OnBootSec = "1min";
        OnUnitActiveSec = "5min";
      };
    };

    environment.persistence."/per".directories = [
      {
        directory = "/var/lib/homepage-dashboard";
        user = "homepage-dashboard";
        group = "homepage-dashboard";
        mode = "0700";
      }
    ];
  };
}
