# Log aggregation: Loki stores the fleet's journald logs and Grafana queries
# them next to the metrics, so a failed deploy, a probe failure or a vitals
# finding can be followed to the lines that caused it. The aggregator host runs
# Loki; every host (the aggregator included) ships its journal through Grafana
# Alloy, so one Grafana spans the whole fleet instead of one journald per host.
#
# Alloy reads the journal directly rather than going through the OpenTelemetry
# collector: journald is the source and Loki the sink, neither speaks OTLP, and
# the collector's metrics pipeline is separate from this. Spans already handled
# there stay on loopback; log lines do not carry store paths the way spans do,
# but they are treated with the same default of not leaving the LAN/tailnet.
{
  inputs,
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.modules.system.homelab.logging;
  hl = config.modules.system.homelab;
  inherit (lib) mkIf;

  dataDir = "/var/lib/loki";

  # Loki's local ruler store reads <directory>/<tenant>/<namespace>. Auth is
  # disabled, so the tenant is the fixed "fake" org ID. The rules live in the
  # store, immutable; rule_path below is the only part the ruler writes to.
  lokiRules = pkgs.runCommand "loki-caddy-rules" {} ''
    mkdir -p $out/fake
    install -m444 ${./loki-caddy-rules.yaml} $out/fake/caddy.yaml
  '';

  # The ruler has two ends: Caddy writes the access lines the rules query, and
  # Alertmanager receives the alerts. Without both, the rules would evaluate
  # against nothing or fire into a dead endpoint.
  caddyAlertsEnabled =
    cfg.enable
    && (hl ? caddyProxy)
    && hl.caddyProxy.enable
    && (hl ? monitoring)
    && hl.monitoring.enable
    && hl.monitoring.alerting.enable;

  # Grafana Alloy pipeline. The host label is the only per-machine input: it
  # becomes the `host` stream label, so {host="desktop"} scopes a query to one
  # machine. `unit` and `level` are lifted from journal fields so the error view
  # can filter by service and severity without pattern-matching the message.
  #
  # Two journald properties need correcting before the labels are usable:
  #
  #   - A process that writes to stderr without a syslog prefix reaches the
  #     journal as PRIORITY=6, so a Postgres ERROR, a Python WARNING, a
  #     Jellyfin [ERR], or a Go/Rust `level=error` line is stored as info. The
  #     process stages below read the severity the application itself printed
  #     and override the journald guess; lines that match none of those shapes
  #     keep their journald level.
  #   - The priority keyword is "err", not "error" (and "warning" rather than
  #     "warn"), so a dashboard filtering level="error" saw nothing even for
  #     real journald errors. The relabel rules normalise it first.
  #
  # User units carry their own service name in __journal__systemd_user_unit;
  # without that label every kiosk or status-bar line collapses into
  # user@1000.service and per-service views cannot name the failing unit.
  alloyConfig = endpoint: host: selfJournal: syslog: ''
    loki.relabel "journal" {
      forward_to = []${selfJournal}

      rule {
        source_labels = ["__journal__systemd_unit"]
        target_label  = "unit"
      }

      // sshd names each connection's unit after the peer address, so every
      // SSH session would otherwise become its own indexed stream (135 of
      // 519 series in a measured day). The line still carries the peer
      // address; folding the sessions into the listener's unit keeps the
      // label bounded without losing the evidence.
      rule {
        source_labels = ["unit"]
        regex         = "sshd@.*\\.service"
        target_label  = "unit"
        replacement   = "sshd.service"
      }

      rule {
        source_labels = ["__journal_priority_keyword"]
        target_label  = "level"
      }

      rule {
        source_labels = ["level"]
        regex         = "err|crit|alert|emerg"
        target_label  = "level"
        replacement   = "error"
      }

      rule {
        source_labels = ["level"]
        regex         = "warning"
        target_label  = "level"
        replacement   = "warn"
      }

      rule {
        source_labels = ["level"]
        regex         = "notice"
        target_label  = "level"
        replacement   = "info"
      }

      // The capture group is load-bearing: relabel's default replacement is
      // `$1`, so a bare `.+` matches but expands to an empty label value.
      // Systems units have no user unit and do not match at all.
      rule {
        source_labels = ["__journal__systemd_user_unit"]
        regex         = "(.+)"
        target_label  = "user_unit"
      }
    }

    loki.process "levels" {
      forward_to = [loki.write.loki.receiver]

      // A failed probe is an expected outcome, not an application error: the
      // result is the probe_success metric and the Zigbee/HTTP alert rules
      // built on it. blackbox_exporter logs both the probe error and
      // `Probe failed` at error level for every failed probe, which otherwise
      // dominates the fleet error view without adding a second signal.
      stage.match {
        selector            = "{unit=\"prometheus-blackbox-exporter.service\"} |~ \"msg=.*(Probe failed|Error for HTTP request|Error dialing TCP)\""
        action              = "drop"
        drop_counter_reason = "probe_outcome_is_a_metric"
      }

      // logfmt shape: `level=error`, `level="warning"`, `level=DEBUG`.
      stage.regex {
        expression = "(?i)(?:^|\\s)level=(?P<app_level>error|warn(?:ing)?|info|debug|trace|fatal|crit(?:ical)?|alert|emerg|notice)\\b"
      }

      // Python logging (`%asctime - %name - LEVEL - message`), the shape
      // OctoPrint and most Python services print to stderr.
      stage.regex {
        expression = " - (?P<app_level>DEBUG|INFO|WARNING|WARN|ERROR|CRITICAL) - "
      }

      // Jellyfin/.NET prefixes each line with a three-letter level.
      stage.regex {
        expression = "\\[(?P<app_level>ERR|WRN|INF|DBG|FTL|TRC)\\]"
      }

      // nginx writes `2026/12/01 10:00:03 [crit] ...` to stderr, which
      // journald stores at PRIORITY=6: a failed upstream such as `connect() to
      // unix:/run/phpfpm/nextcloud.sock failed` stayed level="info" and never
      // reached the error view. The timestamp anchors the match to nginx's
      // shape, so a bracketed word inside another program's message does not
      // override that program's journald severity.
      stage.regex {
        expression = "^[0-9]{4}/[0-9]{2}/[0-9]{2} [0-9:.]+ \\[(?P<app_level>emerg|alert|crit|error|warn|notice|info|debug)\\]"
      }

      // zigbee2mqtt colourises the level on stdout: `[2026-12-01 08:27:19]
      // ESC[33mwarningESC[39m: ...`. A light that stops answering (`z2m:
      // Failed to ping`) therefore stayed level="info" and the error view
      // never showed a device dropping off the mesh. The colour escape is
      // part of the shape, not noise to strip: it is what keeps the match
      // from firing on the word "warning" inside a message body.
      stage.regex {
        expression = "\\] \\x1b\\[[0-9;]*m(?P<app_level>warning|error)\\x1b\\[39m"
      }

      // Rust env_logger (Vaultwarden): `[timestamp][error][ERROR]`.
      stage.regex {
        expression = "\\]\\[(?P<app_level>error|warn|info|debug|trace)\\]"
      }

      // Shell health checks emit `ERROR:`/`WARNING:` at line start;
      // wallpaper-conditions writes `WARNING ...` without the colon.
      stage.regex {
        expression = "^(?P<app_level>ERROR|WARNING|CRITICAL)\\b"
      }

      // AdGuard Home: `2026/11/25 10:00:00.123456 [error] ...`. The
      // fractional seconds are always present in 0.107, so a class without
      // the dot stops before the bracket and the level silently stays at
      // journald's guess.
      stage.regex {
        expression = "^[0-9]{4}/[0-9]{2}/[0-9]{2} [0-9:.]+ \\[(?P<app_level>error|warning|warn|info|debug)\\]"
      }

      // Caddy writes structured JSON to stderr: `{"level":"error",...}`.
      // Character classes keep the quotes out of the River string.
      stage.regex {
        expression = "[{,]\\s*[\"]level[\"]:[\"](?P<app_level>debug|info|warn|error|fatal)[\"]"
      }

      // Home Assistant: `2026-11-25 13:53:56.751+01:00 ERROR (MainThread)`.
      stage.regex {
        expression = "^[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9:.+]+ (?P<app_level>ERROR|WARNING|CRITICAL) [(]"
      }

      // Immich (Nest) colourises the level: `[Nest] 123  - 11/25/2026, ...
      // ERROR [Microservices]`. The scheduler id varies, so skip to the level.
      stage.regex {
        expression = "\\[Nest\\].*?(?P<app_level>ERROR|WARN|LOG|DEBUG|VERBOSE)\\b"
      }

      // `with .Value` keeps a non-matching line from acquiring an empty
      // app_level, which the labels stage would otherwise write as level="".
      stage.template {
        source   = "app_level"
        template = "{{ with .Value }}{{ $l := . | ToLower }}{{ if or (eq $l \"warning\") (eq $l \"wrn\") }}warn{{ else if or (eq $l \"fatal\") (eq $l \"critical\") (eq $l \"crit\") (eq $l \"alert\") (eq $l \"emerg\") (eq $l \"err\") (eq $l \"ftl\") }}error{{ else if or (eq $l \"notice\") (eq $l \"inf\") (eq $l \"log\") }}info{{ else if or (eq $l \"trc\") (eq $l \"verbose\") }}trace{{ else if eq $l \"dbg\" }}debug{{ else }}{{ $l }}{{ end }}{{ end }}"
      }

      stage.labels {
        values = { level = "app_level" }
      }

      // Postgres writes `[pid] ERROR: ...` to stderr without a level prefix;
      // this is the shape behind the oc_mounts duplicate-key flood.
      stage.regex {
        expression = "^\\[[0-9]+\\] (?P<pg_level>ERROR|FATAL|PANIC|WARNING|NOTICE|INFO|LOG|DEBUG[1-5]?|STATEMENT|DETAIL|HINT):"
      }

      stage.template {
        source   = "pg_level"
        template = "{{ with .Value }}{{ if eq . \"WARNING\" }}warn{{ else if or (eq . \"ERROR\") (eq . \"FATAL\") (eq . \"PANIC\") }}error{{ else }}info{{ end }}{{ end }}"
      }

      stage.labels {
        values = { level = "pg_level" }
      }
    }

    loki.source.journal "journal" {
      forward_to    = [loki.process.levels.receiver]
      relabel_rules = loki.relabel.journal.rules
      labels        = {host = "${host}"}
      max_age       = "24h"
    }

    ${syslog}

    loki.write "loki" {
      endpoint {
        url = "${endpoint}/loki/api/v1/push"
      }
    }
  '';

  # The aggregator ships its own journal to the loopback listener; a client
  # host ships wherever it was pointed.
  alloyEndpoint =
    if cfg.shipEndpoint != null
    then cfg.shipEndpoint
    else "http://127.0.0.1:${toString cfg.lokiPort}";
  alloyEnabled = cfg.enable || cfg.shipEndpoint != null;

  # The aggregator ships every journal to its own Loki listener, including
  # Loki's own. Grafana's logs dashboard refreshes every 30 s and cancels the
  # query in flight, which Loki answers with `failed mapping AST` at warn and
  # scheduler `context canceled` errors at error; those lines then arrive back
  # as log entries, and the dashboard carries a pattern list to hide them. The
  # store's own journal is not fleet signal - its health is on the Prometheus
  # scrape - so the aggregator drops it before the pipeline instead of storing
  # and filtering it. Client hosts never run the unit, so the rule is rendered
  # only where Loki stores the logs. The line padding is applied here because
  # an indented string strips the indentation its own lines carry.
  selfJournalRule = lib.optionalString cfg.enable (lib.replaceStrings ["\n"] ["\n  "] ''

    // Dropping the store's own journal breaks the ship-to-itself loop.
    rule {
      source_labels = ["__journal__systemd_unit"]
      regex         = "loki\\.service"
      action        = "drop"
    }'');

  # Syslog receiver for the SLZB coordinator on the aggregator only. The
  # device buffers its boot log and flushes it when the sender starts, so the
  # component exists to keep those lines searchable next to the journald logs.
  # The host label is what makes them visible to the dashboard's host variable;
  # without it the lines are stored but no fleet query selects them. Client
  # hosts keep the receiver out of their config; the listener is UDP and
  # unauthenticated, so the firewall rule below scopes it to the coordinator.
  syslogComponent = lib.optionalString (cfg.enable && cfg.syslogSource != null) ''
    loki.source.syslog "slzb" {
      listener {
        address       = "0.0.0.0:${toString cfg.syslogPort}"
        protocol      = "udp"
        syslog_format = "rfc3164"
        labels        = {job = "syslog", device = "slzb-mr4u", host = "${config.networking.hostName}"}
      }

      forward_to = [loki.process.levels.receiver]
    }
  '';
in {
  options.modules.system.homelab.logging = {
    enable = lib.mkEnableOption "Loki log aggregation (store, query, Grafana datasource)";
    lokiPort = lib.mkOption {
      type = lib.types.port;
      default = inputs.self.lib.homelabPorts.loki;
      description = "Loki HTTP port (loopback, tailnet, and the clientSources list)";
    };
    clientSources = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [];
      description = ''
        LAN addresses (IP or CIDR) allowed to push logs to Loki. The tailnet
        interface is trusted already; an empty list leaves Loki reachable only
        over loopback and the tailnet.
      '';
    };
    shipEndpoint = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = ''
        Loki base URL this host ships its journald to through Alloy. Leave it
        null on the aggregator host, which ships to the local listener; set it
        on client hosts.
      '';
    };
    syslogSource = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = ''
        LAN address allowed to send RFC3164 syslog to the Alloy listener. Set
        it to the Zigbee coordinator's reserved address; null keeps the UDP
        listener and its firewall rule out of the configuration.
      '';
    };
    syslogPort = lib.mkOption {
      type = lib.types.port;
      default = inputs.self.lib.homelabPorts.syslog;
      description = "UDP port of the Alloy syslog listener";
    };
  };

  config = lib.mkMerge [
    (mkIf cfg.enable {
      services.loki = {
        enable = true;
        inherit dataDir;
        # Single-binary filesystem deployment: chunks and the tsdb index live
        # under dataDir, no object store or external services. 30d retention is
        # enforced by the compactor; without retention_enabled + a delete
        # request store, Loki would grow without bound on the pool.
        configuration = {
          auth_enabled = false;
          analytics.reporting_enabled = false;
          server = {
            http_listen_address = "0.0.0.0";
            http_listen_port = cfg.lokiPort;
            grpc_listen_port = 9095;
            # Loki logs every query it answers at info, and Alloy ships its
            # journal back into Loki: the query text becomes a log line whose
            # own searches then match, inflating storage and returning the
            # search itself as a hit. Warnings and errors still ship.
            log_level = "warn";
          };
          common = {
            instance_addr = "127.0.0.1";
            path_prefix = dataDir;
            storage.filesystem = {
              chunks_directory = "${dataDir}/chunks";
              rules_directory = "${dataDir}/rules";
            };
            replication_factor = 1;
            ring.kvstore.store = "inmemory";
          };
          schema_config.configs = [
            {
              from = "2024-01-01";
              store = "tsdb";
              object_store = "filesystem";
              schema = "v13";
              index = {
                prefix = "index_";
                period = "24h";
              };
            }
          ];
          limits_config.retention_period = "30d";
          # Loki derives service_name at ingest from the first label in this
          # list. The upstream default includes `job`, which Alloy sets to its
          # component ID (loki.source.journal.journal), so every journal line
          # would land under one service in Logs Drilldown. user_unit wins for
          # user services, unit covers system services, and device names the
          # SLZB syslog sender.
          limits_config.discover_service_name = ["user_unit" "unit" "device"];
          # Template-based grouping for Logs Drilldown. Patterns are ephemeral
          # (three hours) and live in memory; no extra store is needed.
          pattern_ingester.enabled = true;
          compactor = {
            working_directory = "${dataDir}/compactor";
            retention_enabled = true;
            delete_request_store = "filesystem";
          };
        };
      };

      # Loki is unauthenticated and stores every journal line, so it is not
      # opened LAN-wide the way Grafana is: only the hosts named in
      # clientSources may reach the push API. The tailnet interface is trusted,
      # so a tailnet client needs no rule here. One accept rule per source keeps
      # the generated nftables free of set-literal syntax.
      networking.firewall.extraInputRules = lib.mkIf (cfg.clientSources != [] || cfg.syslogSource != null) (
        lib.concatStringsSep "\n" (
          map
          (source: "ip saddr ${source} tcp dport ${toString cfg.lokiPort} accept")
          cfg.clientSources
          ++ lib.optional (cfg.syslogSource != null)
          "ip saddr ${cfg.syslogSource} udp dport ${toString cfg.syslogPort} accept"
        )
      );

      environment.persistence."/per".directories = [
        {
          directory = dataDir;
          user = "loki";
          group = "loki";
          mode = "0700";
        }
      ];
    })
    (mkIf caddyAlertsEnabled {
      # Rules over the Caddy access lines. monitoring.nix pins Alertmanager to
      # loopback:9093; the ruler uses the v2 API. The local store is a Nix
      # store path, so the API is queryable but writes are unsupported.
      services.loki.configuration.ruler = {
        storage = {
          type = "local";
          local.directory = "${lokiRules}";
        };
        rule_path = "${dataDir}/ruler";
        alertmanager_url = "http://127.0.0.1:9093";
        ring.kvstore.store = "inmemory";
        enable_api = true;
      };
      systemd.tmpfiles.rules = ["d ${dataDir}/ruler 0750 loki loki -"];
    })
    (mkIf alloyEnabled {
      services.alloy.enable = true;
      # Alloy posts an anonymous usage report to stats.grafana.org every two
      # hours. This host's AdGuard resolves that domain to 0.0.0.0, so each
      # attempt fails the TLS handshake and logs a warn line; reporting is
      # optional telemetry, so it is switched off rather than left warning.
      services.alloy.extraFlags = ["--disable-reporting"];
      # The upstream module runs Alloy as a DynamicUser, whose state directory is
      # /var/lib/private/alloy under a /var/lib/private that systemd requires to
      # be mode 0700. Persisting a path inside it fights that setup: the parent
      # comes back 0755 from the persistence tree and systemd aborts the unit
      # with STATE_DIRECTORY, restarting into start-limit-hit. A static user
      # moves the state to /var/lib/alloy, which persists cleanly - the same fix
      # homepage.nix applies to its dashboard. The journal groups go on the user
      # so the process keeps read access to the systemd journal.
      users.users.alloy = {
        isSystemUser = true;
        group = "alloy";
        extraGroups = ["systemd-journal" "adm"];
      };
      users.groups.alloy = {};
      systemd.services.alloy.serviceConfig = {
        DynamicUser = lib.mkForce false;
        User = lib.mkForce "alloy";
        Group = lib.mkForce "alloy";
      };
      # systemd stops units in reverse start order, so ordering Alloy after
      # Loki makes Alloy stop first and flush its queue while the sink is still
      # accepting; without it a switch stops Loki first and Alloy drops the
      # final batch with "connect: connection refused".
      systemd.services.alloy.after = lib.optional cfg.enable "loki.service";
      # Alloy reads the River file once at startup, and the nixpkgs module sets
      # no restart trigger: environment.etc only rewrites the file, so a
      # pipeline edit stayed on disk unused until the next reboot. Watch the
      # rendered file's content, not its path, so a severity rule or a drop
      # rule takes effect with the deploy that carries it.
      systemd.services.alloy.restartTriggers = [
        config.environment.etc."alloy/config.alloy".source
      ];
      environment.etc."alloy/config.alloy".text =
        alloyConfig alloyEndpoint config.networking.hostName selfJournalRule syslogComponent;
      # Alloy keeps its journal read position under its state directory. That
      # lives on tmpfs, so an unpersisted cursor is lost every boot and the last
      # max_age window is shipped again; persisting it lets a restart resume
      # where it stopped instead of duplicating logs in Loki.
      environment.persistence."/per".directories = [
        {
          directory = "/var/lib/alloy";
          user = "alloy";
          group = "alloy";
          mode = "0700";
        }
      ];
    })
  ];
}
