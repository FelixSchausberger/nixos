# Zigbee smart home stack: SMLIGHT SLZB-MR4U LAN coordinator, MQTT broker,
# Zigbee2MQTT and Home Assistant.
#
# Architecture:
#   - The coordinator is reached over the network, not USB: SLZB-OS serves each
#     radio of the MR4U on a TCP port (the MR manual lists 6638/7638 as the
#     per-slot defaults; the device dashboard shows the exact values). Radio 1
#     (EFR32MG26) runs the Zigbee 3.0 coordinator firmware; radio 2
#     (CC2674P10) stays spare for a later Matter-over-Thread border router
#     (services.openthread-border-router + services.matter-server), so the
#     bulbs keep their full Zigbee feature set either way.
#   - Mosquitto binds loopback only and authenticates nobody: its only clients
#     live on this host. The trust level matches the unauthenticated Homepage
#     dashboard behind Tailscale Serve. If a broker client ever appears on the
#     LAN (e.g. ESPHome devices), add listener users with sops passwordFiles
#     and a LAN listener here.
#   - Home Assistant and the Zigbee2MQTT frontend are root-served single-page
#     UIs, so both get dedicated Tailscale Serve ports instead of a Caddy path
#     prefix (same pattern as zellij-web and the Prometheus UI).
{
  config,
  inputs,
  lib,
  pkgs,
  ...
}: let
  cfg = config.modules.system.homelab.smartHome;
  hl = config.modules.system.homelab;

  tailscaleServe = import ../../../lib/tailscale-serve.nix {inherit pkgs;};

  # Ports already claimed by other Tailscale Serve frontends on this host; the
  # two slots below must stay outside it.
  servePorts = [
    hl.zellijWeb.httpsPort
    hl.opencodeWeb.httpsPort
    hl.homepage.httpsPort
    hl.monitoring.prometheusHttpsPort
    hl.vaultwarden.httpsPort
  ];
in {
  options.modules.system.homelab.smartHome = {
    enable = lib.mkEnableOption "MQTT broker, Zigbee2MQTT and Home Assistant";

    coordinatorUrl = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      # Null until the SLZB-MR4U sits on the LAN with a reserved address: a
      # network-dead coordinator would leave zigbee2mqtt restart-looping on
      # this always-on host, which comin auto-deploys to main. The serial
      # address is a plain LAN endpoint, not a secret.
      default = null;
      example = "tcp://192.168.178.20:6638";
      description = ''
        Zigbee coordinator serial URL. This is the SLZB-OS endpoint of the
        radio running the Zigbee coordinator firmware (radio 1 on the MR4U).
      '';
    };

    port = lib.mkOption {
      type = lib.types.port;
      default = inputs.self.lib.homelabPorts.homeAssistant;
      description = ''
        Home Assistant HTTP port. Must match the port in Settings > System >
        Network: that UI value is authoritative for HA, while this option
        feeds the Tailscale Serve upstream and the firewall rules below.
      '';
    };

    httpsPort = lib.mkOption {
      type = lib.types.port;
      default = 8448;
      description = "Tailscale Serve HTTPS port for the Home Assistant UI";
    };

    frontendPort = lib.mkOption {
      type = lib.types.port;
      default = inputs.self.lib.homelabPorts.zigbee2mqtt;
      description = "Zigbee2MQTT frontend loopback port";
    };

    frontendHttpsPort = lib.mkOption {
      type = lib.types.port;
      default = 8449;
      description = "Tailscale Serve HTTPS port for the Zigbee2MQTT frontend";
    };

    lanClients = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [];
      example = ["192.168.178.72"];
      description = ''
        LAN addresses allowed through the host firewall to reach Home
        Assistant directly on the home network (plain HTTP, password-gated by
        HA); one accept rule per client is generated and the tailnet Serve
        front is unaffected. HA's own bind addresses live in Settings >
        System > Network, so adding a client here also requires adding the
        m920q LAN address to the UI's server-host list.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion =
          (!builtins.elem cfg.httpsPort servePorts) && (!builtins.elem cfg.frontendHttpsPort servePorts) && cfg.httpsPort != cfg.frontendHttpsPort;
        message = "modules.system.homelab.smartHome httpsPort/frontendHttpsPort must differ from the zellij-web, opencode-web, homepage, Prometheus and vaultwarden Tailscale Serve ports and from each other";
      }
      {
        assertion = cfg.coordinatorUrl == null || lib.hasPrefix "tcp://" cfg.coordinatorUrl;
        message = "modules.system.homelab.smartHome.coordinatorUrl must be null or a tcp://host:port URL";
      }
    ];

    # --- MQTT broker: loopback clients only, no authentication needed
    services = {
      mosquitto = {
        enable = true;
        # The NixOS module always installs the acl_file plugin, and an empty
        # ACL file is default-deny; pattern readwrite opens every topic so the
        # two local clients can publish and subscribe.
        listeners = [
          {
            address = "127.0.0.1";
            omitPasswordAuth = true;
            # per_listener_settings is on (the module emits it), and mosquitto
            # 2.x refuses anonymous clients unless allow_anonymous is set.
            settings.allow_anonymous = true;
            acl = ["pattern readwrite #"];
          }
        ];
      };

      # --- Zigbee2MQTT: starts once the coordinator exists on the network
      zigbee2mqtt = lib.mkIf (cfg.coordinatorUrl != null) {
        enable = true;
        settings = {
          permit_join = false;
          # Devices that stop reporting show as "unavailable" in Home
          # Assistant after the availability timeout instead of keeping a
          # stale state.
          availability = {
            enabled = true;
          };
          # The MR4U exposes its radios by chip family: 6638 is the EFR32MG26
          # (EmberZNet 8.0.2) and 7638 the TI CC2674P10. The Ember radio carries
          # the Zigbee network here, leaving the TI radio free for the later
          # Thread/Matter path. SLZB-OS serves that serial port over TCP at the
          # stick's reserved address; the adapter name lives under serial.
          serial = {
            port = cfg.coordinatorUrl;
            adapter = "ember";
          };
          frontend = {
            enabled = true;
            host = "127.0.0.1";
            port = cfg.frontendPort;
          };
          # The coordinator's network identity is pinned to the values the
          # bulbs are paired to: Zigbee2MQTT compares them against the adapter
          # and its coordinator backup on every start. Left to the built-in
          # defaults, a changed adapter formed a new network and cleared the
          # device database on 2026-11-24. Changing any value below re-forms
          # the network and requires re-pairing every device.
          advanced = {
            # Channel 25 keeps the mesh clear of the Fritz!Box WiFi band.
            channel = 25;
            # Frontend and logs show when a device last reported; the primary
            # tool when a bulb starts misbehaving.
            last_seen = "ISO_8601";
            pan_id = 6754;
            ext_pan_id = [221 221 221 221 221 221 221 221];
            network_key = [1 3 5 7 9 11 13 15 0 2 4 6 8 10 12 13];
          };
        };
      };

      # --- Home Assistant: publishes the MQTT discovery data Zigbee2MQTT emits
      home-assistant = {
        enable = true;
        # These components are compiled into the HA python env; shelly,
        # octoprint, smlight, apple_tv and bluesound are discovered
        # integrations that would otherwise error-loop on missing modules
        # (apple_tv needs pyatv, bluesound needs pyblu). upnp, fritz and
        # fritzbox are discovered over SSDP/DHCP on the LAN and error-loop on
        # missing getmac, fritzconnection and pyfritzhome. webdav is
        # config-entry-only: the UI backup location is not detected from
        # YAML, so omitting it makes the config flow fail with "Invalid
        # handler specified".
        extraComponents = ["mqtt" "shelly" "octoprint" "webdav" "smlight" "apple_tv" "upnp" "fritz" "fritzbox" "bluesound"];
        config = {
          default_config = {};
          # The UI editors write automations, scripts and scenes to the config
          # directory, but HA only loads them through an explicit include.
          # Without these keys the files exist on disk and never become
          # entities: the Honolulu scene sat in scenes.yaml unloaded from
          # October until 2026-11-23. Absolute paths because configuration.yaml
          # is a Nix store symlink, so a relative include resolves in the store.
          automation = "!include /var/lib/hass/automations.yaml";
          script = "!include /var/lib/hass/scripts.yaml";
          scene = "!include /var/lib/hass/scenes.yaml";
          # The Shelly plugs report power every ~2 s: sensor.m920q_plug_power
          # alone wrote 318k rows in seven days, ~93% of all state rows.
          # Prometheus scrapes the same values every 30 s (monitoring.nix) and
          # Homepage reads the plug directly, so Home Assistant needs no copy;
          # the printer camera's state churn adds nothing either. Lights and
          # switches stay on the default ten-day purge.
          recorder.exclude = {
            entity_globs = ["sensor.m920q_plug_*" "sensor.desktop_plug_*"];
            entities = ["camera.octoprint_camera"];
          };
          # The WebDAV backup location is set in the UI (config-entry-only)
          # and writes onto dpool, which sanoid snapshots and syncoid
          # replicates to the bpool backup disk.
          # No http section: HA 2026.10 migrated the HTTP configuration to
          # /var/lib/hass/.storage/http and deprecated the YAML key. The
          # running instance ignores this section and reports a repair issue
          # while it remains. Binding, port, forwarded-header trust and
          # trusted proxies are managed in Settings > System > Network.
          # No mqtt section: HA 2026.10 removed the mqtt YAML import, and any
          # leftover keys fail integration setup, which retrains the HTTP
          # config trial and re-binds the API to the default addresses.
          # The MQTT integration is added once in the UI (broker
          # 127.0.0.1:1883, the local mosquitto above, no credentials).
        };
      };
    };

    # Home Assistant RSS alone is in the gigabyte range; cap it so a runaway
    # integration cannot evict immich/jellyfin on the 16 GB host (same
    # protection pattern as jellyfin.nix). Z2M would hang on a dead broker, so
    # it must start after mosquitto.
    #
    # Tailscale Serve fronts. Root-served UIs cannot ride a path-stripped
    # Caddy route, so each gets its own Serve port on the node certificate.
    systemd.services = {
      home-assistant.serviceConfig = {
        MemoryMax = "1500M";
        MemoryHigh = "1200M";
      };

      # An unreachable coordinator makes the bridge exit a few seconds into
      # every start, and the module's fixed 10 s RestartSec turned one stick
      # outage (2026-11-17) into 1000 restarts and 33k journal lines in four
      # hours. Exponential backoff to 5 min bounds that rate while still
      # letting the bridge reconnect on its own once the stick returns, which
      # a start limit would forfeit until someone re-armed the unit.
      # Zigbee2MQTT compares the adapter against configuration.yaml and then
      # against coordinator_backup.json on every start. A start where the
      # backup no longer matches takes the form-from-config path, which builds
      # a new network and clears database.db; restoring a known-good backup
      # first keeps the comparison on the form-from-backup path and keeps the
      # paired devices. Refresh the known-good file only after an intentional
      # network change.
      zigbee2mqtt-restore-backup = lib.mkIf (cfg.coordinatorUrl != null) {
        description = "Restore the known-good Zigbee coordinator backup before Zigbee2MQTT starts";
        before = ["zigbee2mqtt.service"];
        unitConfig.RequiresMountsFor = ["/var/lib/zigbee2mqtt" "/per/var/backup/zigbee2mqtt"];
        serviceConfig = {
          Type = "oneshot";
          User = "zigbee2mqtt";
          Group = "zigbee2mqtt";
        };
        script = ''
          set -eu
          source=/per/var/backup/zigbee2mqtt/coordinator_backup.known-good.json
          target=/var/lib/zigbee2mqtt/coordinator_backup.json
          if [ -f "$source" ]; then
            ${pkgs.coreutils}/bin/install -m 0600 "$source" "$target"
          else
            echo "no known-good coordinator backup at $source; leaving the live backup untouched" >&2
          fi
        '';
      };

      zigbee2mqtt = lib.mkIf (cfg.coordinatorUrl != null) {
        after = ["mosquitto.service" "zigbee2mqtt-restore-backup.service"];
        wants = ["mosquitto.service" "zigbee2mqtt-restore-backup.service"];
        serviceConfig = {
          RestartSteps = 4;
          RestartMaxDelaySec = "5min";
        };
      };

      # Zigbee2MQTT 2.x keeps the network cache and entity state in
      # database.db/state.json, but per-device friendly names and member lists
      # live only in devices.yaml and groups.yaml: without them a restore
      # renames every device and loses the four room groups, and the archive
      # copy at /per/mnt/backup inherits the gap. The per dataset's sanoid
      # snapshots are the consistent point-in-time layer underneath.
      zigbee2mqtt-db-backup = lib.mkIf (cfg.coordinatorUrl != null) {
        description = "Copy the Zigbee2MQTT database, state, radio backup and device/group references";
        after = ["zigbee2mqtt.service"];
        serviceConfig = {
          Type = "oneshot";
          User = "zigbee2mqtt";
          Group = "zigbee2mqtt";
        };
        script = ''
          set -eu
          stamp="$(${pkgs.coreutils}/bin/date +%F)"
          for file in database.db state.json coordinator_backup.json devices.yaml groups.yaml; do
            ${pkgs.coreutils}/bin/install -m 0600 "/per/var/lib/zigbee2mqtt/$file" "/per/var/backup/zigbee2mqtt/$file"
            ${pkgs.coreutils}/bin/install -m 0600 "/per/var/lib/zigbee2mqtt/$file" "/per/var/backup/zigbee2mqtt/$file.$stamp"
          done
          ${pkgs.findutils}/bin/find /per/var/backup/zigbee2mqtt -type f \
            -name '*.[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]' -mtime +14 -delete
        '';
      };

      tailscale-serve-home-assistant = lib.mkIf hl.caddyProxy.enable (
        tailscaleServe {
          name = "tailscale-serve-home-assistant";
          description = "Expose Home Assistant via Tailscale Serve";
          inherit (cfg) httpsPort;
          upstreamPort = cfg.port;
          after = ["home-assistant.service"];
          wants = ["home-assistant.service"];
        }
      );

      tailscale-serve-zigbee2mqtt = lib.mkIf (hl.caddyProxy.enable && cfg.coordinatorUrl != null) (
        tailscaleServe {
          name = "tailscale-serve-zigbee2mqtt";
          description = "Expose the Zigbee2MQTT frontend via Tailscale Serve";
          httpsPort = cfg.frontendHttpsPort;
          upstreamPort = cfg.frontendPort;
          after = ["zigbee2mqtt.service"];
          wants = ["zigbee2mqtt.service"];
        }
      );
    };

    systemd.timers.zigbee2mqtt-db-backup = lib.mkIf (cfg.coordinatorUrl != null) {
      wantedBy = ["timers.target"];
      timerConfig = {
        # Awake window, same reason as the other host timers: the chassis
        # blower runs at its quietest between 00:00 and 09:00.
        OnCalendar = "*-*-* 13:50:00";
        Persistent = true;
      };
    };

    # Direct home-network clients (plain HTTP; HA's own login gates them). One
    # accept rule per client keeps the generated nftables free of set-literal
    # syntax (the same pattern as the Loki clientSources rules).
    networking.firewall.extraInputRules = lib.mkIf (cfg.lanClients != []) (
      lib.concatMapStringsSep "\n"
      (client: "ip saddr ${client} tcp dport ${toString cfg.port} accept")
      cfg.lanClients
    );

    # State directories survive reboots on the impermanence host. The tmpfiles
    # rules create them under the mount source directly so the ordering
    # against the impermanence bind mounts cannot shadow them (the same
    # workaround as jellyfin.nix).
    #
    # Home Assistant keeps its HTTP configuration in
    # /var/lib/hass/.storage/http: the http section of configuration.yaml was
    # migrated there and is ignored, so the module no longer declares one.
    # Binding, port and proxy trust live in Settings > System > Network; the
    # store is part of the config backup. If the state directory is rebuilt
    # without restoring a backup, HA falls back to all interfaces on 8123
    # with no forwarded-header trust, so reapply those settings in the UI.
    systemd.tmpfiles.rules =
      [
        "d /per/var/lib/hass 0700 hass hass -"
        "d /per/var/lib/mosquitto 0700 mosquitto mosquitto -"
        # The includes in configuration.yaml fail config validation when the
        # file is missing, and a rebuilt state directory has none of them.
        # `f` writes the argument only while the file is absent, so anything
        # the UI saved survives; `[]` matches HA's own automations template,
        # while scene/script accept an empty file.
        "f /per/var/lib/hass/automations.yaml 0600 hass hass - []"
        "f /per/var/lib/hass/scenes.yaml 0600 hass hass -"
        "f /per/var/lib/hass/scripts.yaml 0600 hass hass -"
      ]
      ++ lib.optionals (cfg.coordinatorUrl != null) [
        "d /per/var/lib/zigbee2mqtt 0700 zigbee2mqtt zigbee2mqtt -"
        "d /per/var/backup/zigbee2mqtt 0700 zigbee2mqtt zigbee2mqtt -"
      ];

    environment.persistence."/per".directories =
      [
        {
          directory = "/var/lib/hass";
          user = "hass";
          group = "hass";
          mode = "0700";
        }
        {
          directory = "/var/lib/mosquitto";
          user = "mosquitto";
          group = "mosquitto";
          mode = "0700";
        }
      ]
      ++ lib.optionals (cfg.coordinatorUrl != null) [
        {
          directory = "/var/lib/zigbee2mqtt";
          user = "zigbee2mqtt";
          group = "zigbee2mqtt";
          mode = "0700";
        }
      ];
  };
}
