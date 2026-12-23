{
  config,
  inputs,
  lib,
  pkgs,
  ...
}: let
  cfg = config.modules.system.homelab.monitoring;
  hl = config.modules.system.homelab;
  inherit (lib) mkIf;

  # node_exporter's textfile collector reads this directory; the maintenance
  # health-check and the Zigbee2MQTT device counter write Prometheus metrics
  # here as small .prom files.
  textfileDirectory = "/var/lib/node-exporter/textfile";

  tailscaleServe = import ../../../lib/tailscale-serve.nix {inherit pkgs;};
  smartctlWrapper = import ../../../lib/smartctl-wrapper.nix {inherit pkgs;};

  # Grafana's file provider watches `options.path` as a directory. Pointing it
  # at the JSON file itself provisions the dashboard but fails the watcher with
  # "error watching folder" on every start, so each provider gets a directory
  # holding a real copy of its dashboard under a stable file name (a symlink
  # would depend on how the provider enumerates entries).
  dashboardProviderPath = name: dashboard:
    pkgs.runCommand "grafana-dashboard-${name}" {} ''
      mkdir -p $out
      install -m 0644 ${dashboard} $out/${name}.json
    '';

  blackboxConfig = pkgs.writeText "blackbox.yml" ''
    modules:
      http_2xx:
        prober: http
        http:
          valid_status_codes:
            - 200
            - 302
            - 401
          follow_redirects: true
      # Resolves through AdGuard, the LAN resolver, over plain UDP. A SERVFAIL
      # or timeout here is what LAN clients experience.
      dns_udp:
        prober: dns
        timeout: 5s
        dns:
          query_name: example.com
          query_type: A
          preferred_ip_protocol: ip4
          valid_rcodes:
            - NOERROR
      # Raw WAN reachability and RTT, catching link loss and bufferbloat that
      # starve DNS before any service starts failing.
      icmp_wan:
        prober: icmp
        timeout: 5s
        icmp:
          preferred_ip_protocol: ip4
      # Raw TCP connect shared by the AMT WAN path and the Zigbee coordinator
      # probe: a refused connect is the signal, no payload is exchanged.
      tcp_connect:
        prober: tcp
        timeout: 5s
        tcp:
          preferred_ip_protocol: ip4
  '';

  # Probes carry the probed endpoint as the scrape target; these relabels move
  # it to __param_target, record it as instance, and point the actual scrape
  # at the local prober exporter (blackbox 9115, json 7979). Shared by the
  # HTTP, DNS, ICMP and wall-power jobs.
  proberRelabel = port: [
    {
      source_labels = ["__address__"];
      target_label = "__param_target";
    }
    {
      source_labels = ["__param_target"];
      target_label = "instance";
    }
    {
      target_label = "__address__";
      replacement = "127.0.0.1:${toString port}";
    }
  ];

  hasWallPlugs = cfg.wallPower.plugs != {};

  inherit (hl) smartHome;
  # Zigbee probes exist only with a configured coordinator URL; the TCP probe
  # derives its target from it and the frontend probe from frontendPort.
  smartHomeProbes = smartHome.enable && smartHome.coordinatorUrl != null;

  # The alerting host's own name. Every scrape job carries it as a `host`
  # label so alert rules, notification titles and the local ntfy topic all
  # name the source machine; the one remote job (node-desktop) overrides it.
  localHost = config.networking.hostName;

  # True only when the logging module is imported and enabled. Guards the Loki
  # datasource and logs dashboard so a host that runs monitoring without it
  # provisions neither.
  loggingEnabled = hl ? logging && hl.logging.enable;

  # Alloy ships the journal on the aggregator and on every host pointed at a
  # remote Loki, so its scrape gate differs from the Loki one.
  alloyEnabled = hl ? logging && (hl.logging.enable || hl.logging.shipEndpoint != null);

  # Prometheus alert rules: evaluated by the local Prometheus and routed by
  # Alertmanager to alertmanager-ntfy, which reads the ntfy priority verbatim
  # from `alert.labels.priority`. `for = 2m` matches the former Grafana rule
  # cadence. Annotations are Prometheus-templated, so `summary` names the host
  # and `description` can quote the offending mountpoint or value.
  mkRuleFor = for: name: priority: summary: description: expr: {
    alert = name;
    inherit expr;
    "for" = for;
    labels.priority = priority;
    annotations = {
      summary = "${summary} on {{ $labels.host }}";
      inherit description;
    };
  };
  # Most rules need the same 2m hold.
  mkRule = mkRuleFor "2m";

  # tmpfs/overlay-style pseudo-filesystems never warrant a capacity page; the
  # size floor drops small non-ZFS boot partitions. A 511 MiB vfat ESP on the
  # desktop read as under 10% free and paged the ZFS-oriented rule (2026-10),
  # which was never the rule's intent.
  fsFstype = ''fstype!~"tmpfs|ramfs|squashfs|overlay|devtmpfs|efivarfs|iso9660|mqueue|hugetlbfs"'';
  fsSize = "node_filesystem_size_bytes{${fsFstype}}";
  fsAvail = "node_filesystem_avail_bytes{${fsFstype}}";

  alertRuleGroups =
    (lib.optionals hl.nextcloud.enable [
      (mkRule "NextcloudDown" "urgent" "Nextcloud is down"
        "Nextcloud is not answering HTTP health probes ({{ $labels.instance }})"
        ''probe_success{job="blackbox",app="nextcloud"} == 0'')
    ])
    ++ (lib.optionals hl.rustical.enable [
      (mkRule "RusticalDown" "urgent" "RustiCal is down"
        "RustiCal is not answering HTTP health probes ({{ $labels.instance }})"
        ''probe_success{job="blackbox",app="rustical"} == 0'')
    ])
    ++ (lib.optionals hl.immich.enable [
      (mkRule "ImmichDown" "urgent" "Immich is down"
        "Immich is not answering HTTP health probes ({{ $labels.instance }})"
        ''probe_success{job="blackbox",app="immich"} == 0'')
    ])
    ++ (lib.optionals hl.jellyfin.enable [
      (mkRule "JellyfinDown" "urgent" "Jellyfin is down"
        "Jellyfin is not answering HTTP health probes ({{ $labels.instance }})"
        ''probe_success{job="blackbox",app="jellyfin"} == 0'')
    ])
    ++ (lib.optionals hl.navidrome.enable [
      (mkRule "NavidromeDown" "urgent" "Navidrome is down"
        "Navidrome is not answering HTTP health probes ({{ $labels.instance }})"
        ''probe_success{job="blackbox",app="navidrome"} == 0'')
    ])
    ++ (lib.optionals hl.vaultwarden.enable [
      (mkRule "VaultwardenDown" "urgent" "Vaultwarden is down"
        "Vaultwarden is not answering HTTP health probes ({{ $labels.instance }})"
        ''probe_success{job="blackbox",app="vaultwarden"} == 0'')
    ])
    ++ (lib.optionals smartHomeProbes [
      (mkRule "Zigbee2MQTTDown" "urgent" "Zigbee2MQTT is down"
        "Zigbee2MQTT is not serving its frontend; the bridge process is not running (coordinator, MQTT broker or configuration failure)"
        ''probe_success{job="blackbox",app="zigbee2mqtt"} == 0'')
      (mkRule "ZigbeeCoordinatorDown" "urgent" "Zigbee coordinator is unreachable"
        "The SLZB coordinator is not accepting serial connections ({{ $labels.instance }}); if its Coordinator mode is USB, switch it back to LAN, otherwise reseat its cable"
        ''probe_success{job="blackbox-zigbee"} == 0'')
      (mkRuleFor "10m" "ZigbeeDevicesMissing" "high" "Zigbee2MQTT is missing devices"
        "The Zigbee2MQTT database holds fewer devices than devices.yaml declares ({{ $value }}); restore database.db from the last known-good copy before re-pairing"
        ''(zigbee2mqtt_devices < zigbee2mqtt_devices_expected) or zigbee2mqtt_devices == 0'')
    ])
    ++ (lib.optionals hl.adguardhome.enable [
      (mkRule "AdGuardDown" "urgent" "AdGuard Home DNS is down"
        "AdGuard Home is not responding"
        ''up{job="adguard"} == 0 or adguard_running == 0'')
      (mkRule "DnsResolutionFailed" "urgent" "LAN DNS resolution is failing"
        "AdGuard Home is not resolving queries; LAN name resolution is failing"
        ''probe_success{job="blackbox-dns"} == 0'')
    ])
    ++ (lib.optionals hl.backup.enable [
      (mkRule "BackupFailed" "high" "A backup job failed"
        "A ZFS snapshot or replication job (sanoid/syncoid) ended in failed state; backups are incomplete until fixed"
        ''node_systemd_unit_state{name=~".*(sanoid|syncoid).*[.]service",state="failed"} == 1'')
      # Success, not attempts: each unit stamps its route only when it exits
      # 0, so this age measures the last completed backup. A failed run keeps
      # the previous stamp and the route stays stale until it succeeds.
      # Joins are scoped to (host, route): the m920q and the desktop both
      # export route="home" and route="per", and on(route) alone would compare
      # each host's timestamp with the other host's max age. That applied the
      # m920q's 26h threshold to the desktop's 8d routes and let a success on
      # one host hide a never-succeeded route on the other.
      (mkRuleFor "10m" "BackupStale" "high" "A backup route is stale"
        "{{ $labels.description }} last succeeded {{ $value | humanizeDuration }} ago"
        ''time() - backup_last_success_timestamp_seconds > on(host, route) backup_max_age_seconds'')
      # A route that never succeeded has no last-success sample to age, so it
      # gets its own rule after a day from first configuration. Alertmanager
      # repeats this one weekly instead of every 4h: the fix is a
      # configuration change, not patience.
      (mkRuleFor "10m" "BackupNeverSucceeded" "high" "A backup route has never succeeded"
        "{{ $labels.description }} has had no successful run in {{ $value | humanizeDuration }} since it was configured"
        ''(time() - backup_route_first_seen_timestamp_seconds > on(host, route) backup_first_run_grace_seconds) and on(host, route) (backup_route_expected unless on(host, route) backup_last_success_timestamp_seconds)'')
      # The desktop is normally off, and its node-exporter series disappear
      # with it: the route rules cannot age a sample that is not being
      # scraped. This measures the absence itself. Three missed weekly pulls
      # is well past a gap between gaming sessions and means the archive and
      # vault DR copies have stopped leaving the chassis.
      (mkRuleFor "21d" "DesktopIdle" "default" "The desktop has not been online for 21 days"
        "The desktop holds the only archive and vault-DR copies outside the m920q chassis; it has not answered the node-exporter scrape for 21 days, so those copies are not being refreshed"
        ''up{job="node-desktop"} == 0'')
    ])
    ++ (lib.optionals cfg.fritzbox.enable [
      (mkRule "FritzboxWanDown" "urgent" "Fritz!Box WAN link is down"
        "Fritz!Box WAN physical link is down"
        "fritz_wan_phys_link_status == 0")
      (mkRule "WanUnreachable" "urgent" "Public internet is unreachable"
        "Public internet is unreachable over ICMP (uplink down or dropping packets)"
        ''probe_success{job="blackbox-icmp"} == 0'')
      (mkRule "WanHighLatency" "high" "WAN latency is high"
        "ICMP round-trip to the public internet exceeds 500 ms (bufferbloat starving DNS)"
        ''probe_duration_seconds{job="blackbox-icmp"} > 0.5'')
    ])
    ++ lib.optionals loggingEnabled [
      # The distributor counter is the only fleet-wide line count, because every
      # host pushes to this Loki. Baseline measured 2026-11: ~12k lines/h over
      # 15m (7.8k/h over 24h), so 60k is five times the normal rate. `sum by
      # (host)` keeps the label mkRule's summary template interpolates; `host`
      # is the aggregator, not the sender, so per-host attribution stays in the
      # logs dashboard. The 15m rate window plus a 15m hold rides out rebuild
      # and deploy bursts of a minute or two.
      (mkRuleFor "15m" "LogStorm" "high" "Log ingestion is storming"
        "Loki ingested {{ $value | humanize }} lines/h over the last 15 minutes, five times the fleet baseline; a unit is probably looping on an error"
        ''sum by (host) (rate(loki_distributor_lines_received_total[15m])) * 3600 > 60000'')
      # The shipper is only scraped on the aggregator, so these two rules cover
      # the m920q pipeline. A client host that stops shipping is still silent;
      # closing that gap needs a per-host volume rule in the Loki ruler.
      (mkRule "AlloyDown" "high" "Alloy is not shipping logs"
        "Alloy's metrics endpoint is unreachable on {{ $labels.host }}; journald lines are no longer reaching Loki"
        ''up{job="alloy"} == 0'')
      (mkRule "LokiDown" "urgent" "Loki is unreachable"
        "Loki's metrics endpoint is unreachable on {{ $labels.host }}; the fleet has no log store"
        ''up{job="loki"} == 0'')
      # Zero drops is the normal state; any sustained drop means the pipeline
      # is discarding lines it was configured to keep. `reason` stays in the
      # grouping so the notification names the failing path.
      (mkRuleFor "10m" "LogShippingDropped" "high" "Alloy is dropping log entries"
        "Alloy dropped {{ $value | humanize }} entries/s on {{ $labels.host }} (reason {{ $labels.reason }}); the pipeline is losing lines"
        ''sum by (host, reason) (rate(loki_write_dropped_entries_total[10m])) > 0'')
      # A one-hour window keeps a Loki restart from looking like a fleet-wide
      # stall: the pre-restart lines stay in the rate. 500/h is far below the
      # measured 8k/h baseline, so only a real shipping outage trips it.
      (mkRuleFor "10m" "LogIngestionStalled" "high" "Log ingestion has stalled"
        "Loki accepted only {{ $value | humanize }} lines/h over the last hour ({{ $labels.host }}); shipping is stalled or the store is unreachable"
        ''sum by (host) (rate(loki_distributor_lines_received_total[1h])) * 3600 < 500'')
    ]
    ++ [
      (mkRule "NodeExporterDown" "urgent" "Node exporter is unreachable"
        "Node exporter is unreachable; system metrics are unavailable"
        ''up{job="node"} == 0'')
      (mkRule "FilesystemFull" "urgent" "Filesystem nearly full"
        "Persistent filesystem {{ $labels.mountpoint }} ({{ $labels.device }}) is at {{ $value | humanizePercentage }} free"
        ''(${fsAvail} / ${fsSize}) < 0.1 and ${fsSize} > 2e9'')
      (mkRule "FilesystemWarn" "high" "Filesystem low on free space"
        "Persistent filesystem {{ $labels.mountpoint }} ({{ $labels.device }}) is at {{ $value | humanizePercentage }} free; runaway writes head toward FilesystemFull"
        ''(${fsAvail} / ${fsSize}) < 0.2 and ${fsSize} > 2e9'')
      # A degraded pool keeps serving and its backup jobs still succeed, so
      # nothing else pages; ZED's statechange is the only immediate signal and
      # a misnamed zedlet silences it. The zfs collector exports one series per
      # state, so the expression has to name the unhealthy states.
      (mkRule "ZfsPoolDegraded" "high" "ZFS pool {{ $labels.zpool }} is degraded"
        "A device in pool {{ $labels.zpool }} is degraded; run 'zpool status -v' and clear or replace it. Backups still run but carry no redundancy"
        ''node_zfs_zpool_state{state="degraded"} == 1'')
      (mkRule "ZfsPoolUnavailable" "urgent" "ZFS pool {{ $labels.zpool }} is {{ $labels.state }}"
        "Pool {{ $labels.zpool }} has a faulted, removed, unavailable or suspended device; writes fail until it is restored"
        ''node_zfs_zpool_state{state=~"faulted|removed|unavail|suspended"} == 1'')
      # A pool that fails to import has no state series, so the two rules
      # above cannot see it; the single-device backup pools are exactly the
      # case (USB disk unplugged or dead). The desktop guard keeps its normal
      # power-off from paging.
      (mkRuleFor "30m" "BackupPoolMissing" "high" "The backup pool is not imported"
        "{{ $labels.zpool }} is not imported on {{ $labels.host }}; the backup disk is missing or failed to import"
        ''(absent(node_zfs_zpool_state{host="m920q",zpool="bpool"}) and on() (up{job="node"} == 1)) or (absent(node_zfs_zpool_state{host="desktop",zpool="bpool"}) and on() (up{job="node-desktop"} == 1))'')
    ]
    ++ lib.optionals config.services.prometheus.exporters.smartctl.enable [
      # smartd stays the SMART pager on the m920q: its -a includes -H (NVMe
      # Critical Warning, spare-below-threshold included) and -l error,
      # delivered through ntfy-smart-notify. These rules cover what it does
      # not: the desktop (whose smartd has no ntfy path), wear, low spare,
      # new media errors and exporter silence. A bare > 0 would latch forever
      # on a historical error, hence the media rule's 24h increase. The 10m
      # holds span two 5m scrapes.
      (mkRuleFor "10m" "SmartExporterDown" "high" "SMART exporter is unreachable"
        "The smartctl exporter is unreachable; drive wear and media-error metrics are stale"
        ''up{job="smartctl"} == 0'')
      (mkRuleFor "10m" "DesktopSmartExporterDown" "high" "The desktop SMART exporter is unreachable"
        "The smartctl exporter is unreachable while the desktop is up; drive wear and media-error metrics are stale"
        ''(up{job="smartctl-desktop"} == 0) and on() (up{job="node-desktop"} == 1)'')
      # smartd's SAT view of the USB backup drive cannot read its health log;
      # the exporter's sntasmedia path can, so page here when it fails.
      (mkRuleFor "10m" "M920qUsbDriveFailing" "urgent" "The m920q USB backup SSD reports SMART failure"
        "{{ $labels.device }} reports failing SMART health on the m920q USB backup drive; back up and replace it"
        ''smartctl_device_smart_status{host="m920q",device=~"usb-Micron_CT4000X10PROSSD9.*"} == 0'')
      (mkRuleFor "1h" "SmartMediaErrors" "high" "New SSD media errors"
        "{{ $value | humanize }} new media error(s) on {{ $labels.device }} in the last 24h"
        ''increase(smartctl_device_media_errors[24h]) > 0'')
      # Wear is a planning signal, so 80% used leaves time to order a
      # replacement; the drive's own critical-warning threshold is much later.
      (mkRuleFor "1h" "SmartNvmeWearHigh" "default" "NVMe wear is high"
        "{{ $labels.device }} has used {{ $value }}% of its rated endurance; plan a replacement"
        ''smartctl_device_percentage_used >= 80'')
      (mkRuleFor "1h" "SmartSataWearHigh" "default" "SATA SSD wear is high"
        "{{ $labels.device }} has used {{ $value }}% of its wear indicator; plan a replacement"
        ''100 - smartctl_device_attribute{attribute_name="Media_Wearout_Indicator",attribute_value_type="value"} >= 80'')
      # The drive's own spare threshold (usually 10%) pages through smartd on
      # the m920q; 20% gives earlier notice of a degrading NVMe.
      (mkRuleFor "1h" "SmartSpareLow" "high" "NVMe available spare is low"
        "{{ $labels.device }} has only {{ $value }}% spare blocks left; the drive is degrading"
        ''smartctl_device_available_spare < 20'')
      # ATA media health lives in attributes, not an NVMe log. The reserved
      # space threshold is the drive's prefail point; warning at 10% gives
      # notice before it, and this is the only pager for the desktop's SATA
      # backup (its smartd has no ntfy path). Reallocated or reported-
      # uncorrectable sectors are already media loss, so any nonzero raw
      # value is actionable.
      (mkRuleFor "1h" "SmartSataSpareLow" "high" "SATA SSD available spare is low"
        "{{ $labels.device }} has {{ $value }}% reserved blocks left; the drive is degrading"
        ''smartctl_device_attribute{attribute_name="Available_Reservd_Space",attribute_value_type="value"} < 10'')
      (mkRuleFor "1h" "SmartSataSectorErrors" "high" "SATA SSD reports reallocated or uncorrectable sectors"
        "{{ $labels.device }} reports {{ $value }} {{ $labels.attribute_name }}; the drive is losing media"
        ''smartctl_device_attribute{attribute_name=~"Reallocated_Sector_Ct|Reported_Uncorrect",attribute_value_type="raw"} > 0'')
    ]
    ++ lib.optionals config.modules.system.maintenance.enable [
      # Tripwire for the disabled managed collector: garbageCollector.strategy
      # is "disabled" (sops-common), so determinate-nixd must never trim the
      # store on its own. An absent series (pre-first-run deploy gap) does not
      # fire; only a sustained storm does.
      (mkRule "NixdGcStorm" "high" "determinate-nixd GC storm"
        "determinate-nixd managed GC ran more than 3 times in 90 minutes"
        "nixd_gc_runs_last_90min > 3")
      # Host health signals formerly pushed by the shell health-check. Moving
      # them here gives Alertmanager dedup and repeat_interval instead of an
      # hourly re-notify, and covers the desktop through the node-desktop job.
      (mkRule "ServiceFailed" "high" "A systemd unit failed"
        "{{ $labels.name }} ({{ $labels.type }}) is in failed state"
        ''node_systemd_unit_state{state="failed"} == 1'')
      (mkRuleFor "10m" "MemoryPressure" "high" "Memory is nearly exhausted"
        "Only {{ $value | humanizePercentage }} of memory is available; the OOM killer may start reaping"
        ''node_memory_MemAvailable_bytes / node_memory_MemTotal_bytes < 0.1'')
      (mkRule "CpuTemperature" "urgent" "CPU package temperature is critical"
        "CPU package at {{ $value }} C; check cooling"
        ''node_thermal_zone_temp{type="x86_pkg_temp"} >= 90'')
    ]
    ++ lib.optionals (config.services.vitals.enable or false) [
      # Backstop for sub-threshold accumulation: each discrete failure above
      # has its own rule, while the composite score is the only signal that
      # sums many warnings which individually never cross a threshold. Reads
      # the raw series, not the smoothed one: smoothing lags, and lag is the
      # property this rule must not have.
      (mkRuleFor "10m" "VitalsScoreLow" "high" "Host health score is low"
        "The vitals health score is {{ $value | humanize }} (below 60); issues are accumulating across units and resources"
        ''vitals_health_score{type="raw"} < 60'')
    ]
    ++ lib.optionals (config.services.nixpkgsVulnerabilityScan.enable or false) [
      # A finding is a point-in-time fact, not a log line: the scan rewrites the
      # series daily, so the hold only suppresses a scan that overlaps a deploy.
      # The priorities are ntfy's names, not CVSS levels.
      (mkRuleFor "1h" "NixpkgsVulnerability" "high" "Known CVEs affect the running system"
        "{{ $value }} {{ $labels.severity }} CVE(s) affect direct packages in the running closure"
        ''nixpkgs_vulnerabilities_direct_cves{severity=~"critical|high"} > 0'')
      (mkRuleFor "1h" "NixpkgsVulnerabilityScanStale" "default" "The vulnerability scan is stale"
        "No successful scan in {{ $value | humanizeDuration }}; the homepage card is showing old data"
        ''time() - nixpkgs_vulnerabilities_last_success_timestamp_seconds > 8 * 86400'')
      (mkRuleFor "1h" "NixpkgsVulnerabilityTrackerStale" "default" "The vulnerability tracker index is stale"
        "The tracker index is {{ $value | humanizeDuration }} old; the weekly refresh has been failing"
        ''nixpkgs_vulnerabilities_tracker_age_seconds > 14 * 86400'')
    ]
    ++ lib.optionals hl.nextcloud.enable [
      (mkRule "PostgresDown" "high" "PostgreSQL exporter is unreachable"
        "PostgreSQL exporter is unreachable"
        ''up{job="postgres"} == 0'')
    ]
    ++ lib.optionals (config.services.comin.enable or false) [
      # The exporter's explicit failure gauges. A wedged-but-active daemon
      # keeps them at 0; that state is covered by comin_health_stuck below.
      (mkRule "CominBuildFailed" "high" "comin build failed"
        "comin could not build the latest generation; the host is not converging"
        ''comin_last_build_failed == 1'')
      (mkRule "CominEvalFailed" "high" "comin evaluation failed"
        "comin could not evaluate the latest generation"
        ''comin_last_eval_failed == 1'')
      # The deployment record survives a comin restart; the last-deployment
      # gauge is reset with the process, which hides a failed deployment whose
      # unit failure made the healthcheck restart comin.
      (mkRule "CominDeploymentFailed" "urgent" "comin deployment failed"
        "comin could not activate the latest generation"
        ''comin_deployment_info{status="failed"} == 1'')
      (mkRuleFor "15m" "CominFetchFailed" "high" "comin fetch failed"
        "comin could not fetch {{ $labels.remote_name }}; convergence is stalled"
        ''comin_last_fetch_failed == 1'')
      # Backstop for the healthcheck's direct notification: the timer also
      # writes this metric, so a lost ntfy message still pages.
      (mkRuleFor "10m" "CominStuck" "urgent" "comin is stuck"
        "The comin healthcheck reports {{ $labels.reason }}; deployments are not converging (a restart was attempted)"
        ''comin_health_stuck == 1'')
      (mkRuleFor "5m" "CominHealthStale" "high" "comin healthcheck is stale"
        "The comin healthcheck has not updated its metric for {{ $value | humanizeDuration }}; the timer or service is not running"
        ''time() - comin_health_last_check_timestamp_seconds > 1200'')
    ]
    ++ [
      # A FlakeHub static token cannot renew itself, and the first symptom of
      # expiry is every flake operation failing with 401 (2026-11-11).
      (mkRule "FlakehubTokenExpiringSoon" "high" "FlakeHub token expires soon"
        "The FlakeHub token expires in less than 7 days and has to be renewed by hand with determinate-nixd auth login"
        "(nix_flakehub_token_expiry_timestamp_seconds - time()) < 7 * 86400")
    ]
    ++ lib.optionals cfg.alerting.opencodeWebHealth [
      (mkRule "OpenCodeWebDown" "high" "The OpenCode shared server is down"
        "opencode-web.service is not active; agent sessions cannot reach the shared server"
        "opencode_web_up == 0")
      (mkRule "OpenCodeWebOomKilled" "high" "The OpenCode shared server was OOM-killed"
        "The kernel OOM killer killed a process in opencode-web.service; a tool shell or the server itself lost memory"
        "increase(opencode_web_oom_kills_total[10m]) > 0")
      (mkRule "OpenCodeWebRestarted" "high" "The OpenCode shared server restarted"
        "opencode-web.service was restarted automatically; in-flight tool calls may have been aborted"
        "increase(opencode_web_restarts_total[10m]) > 0")
      (mkRuleFor "10m" "OpenCodeWebHealthStale" "high" "The OpenCode health check is stale"
        "The opencode-web-health timer has not updated its metrics for {{ $value | humanizeDuration }}"
        "time() - opencode_web_last_check_timestamp_seconds > 300")
    ];

  # No closure-size alert is defined here: closure bytes and store-path counts
  # are dominated by nixpkgs churn from the 6-hourly lock refresh, so a
  # threshold would fire on routine updates rather than on config regressions.
  # The config-health Grafana dashboard is the surface for that signal.
  homelabGroups = [
    {
      name = "homelab";
      rules = alertRuleGroups;
    }
  ];

  # Wall-power measurement: the Shelly plug meters the whole machine at the
  # outlet over local HTTP RPC (no cloud). apower is the instantaneous WALL
  # draw in watts, aenergy.total the cumulative Wh counter — both are wall
  # power by definition; CPU/GPU series come from the node exporter and must
  # never be labelled as system power.
  shellyConfig = pkgs.writeText "json-exporter-shelly.yml" ''
    modules:
      default:
        metrics:
          - name: wall_power_watts
            valuetype: gauge
            help: Wall power metered by the Shelly plug (instantaneous)
            path: '{ .apower }'
          - name: wall_energy_wh_total
            valuetype: counter
            help: Cumulative wall energy counter of the Shelly plug since power-on (Wh)
            path: '{ .aenergy.total }'
  '';

  # Grafana provisions these dashboard files verbatim; the assertions below
  # read the same provider list at evaluation time, so a malformed dashboard, a
  # drifted UID or a query aimed at a datasource this host does not provision
  # fails the deploy instead of rendering an empty panel. Deriving the list from
  # the providers keeps the asserted set identical to the provisioned one.
  # Each provider path is the directory dashboardProviderPath builds, so the
  # dashboard file inside it is named after the provider.
  grafanaDashboards =
    map (provider: {
      inherit (provider) name;
      json = builtins.fromJSON (builtins.readFile "${provider.options.path}/${provider.name}.json");
    })
    config.services.grafana.provision.dashboards.settings.providers;

  # Every provisioned dashboard is a v2 resource: the UID is metadata.name and
  # the layout lives in spec.elements/spec.layout.
  dashboardUid = dashboard: dashboard.json.metadata.name or "";

  dashboardTitle = dashboard: dashboard.json.spec.title or "";

  # Every object under a `datasource` key at any depth: panel queries,
  # variables and annotations all reference datasources this way.
  datasourceRefs = node:
    if builtins.isAttrs node
    then
      lib.optionals (node ? datasource) [node.datasource]
      ++ lib.concatLists (map datasourceRefs (builtins.attrValues node))
    else if builtins.isList node
    then lib.concatLists (map datasourceRefs node)
    else [];

  # v2 layouts point at elements by name, so every panel must be referenced
  # exactly once or it is either invisible or dangling.
  elementRefs = node:
    if builtins.isAttrs node
    then
      lib.optionals ((node.kind or null) == "ElementReference") [node.name or ""]
      ++ lib.concatLists (map elementRefs (builtins.attrValues node))
    else if builtins.isList node
    then lib.concatLists (map elementRefs node)
    else [];

  # `grafana` and `-- Grafana --` are the built-in annotation datasource; a
  # `$var` reference resolves to a datasource variable at view time.
  provisionedDatasourceUids =
    map (datasource: datasource.uid)
    config.services.grafana.provision.datasources.settings.datasources;
  validDatasourceRef = ref: let
    uid = ref.uid or ref.name or "";
  in
    lib.hasPrefix "$" uid
    || builtins.elem uid (provisionedDatasourceUids ++ ["grafana" "-- Grafana --"]);

  dashboardAssertions =
    lib.concatMap (
      dashboard: let
        elements = dashboard.json.spec.elements or {};
        names = builtins.attrNames elements;
        ids = map (name: elements.${name}.spec.id or null) names;
      in [
        {
          assertion = dashboardUid dashboard != "";
          message = "Grafana dashboard ${dashboard.name} has no UID";
        }
        {
          assertion = dashboardTitle dashboard != "";
          message = "Grafana dashboard ${dashboard.name} has no title";
        }
        {
          assertion = builtins.all validDatasourceRef (datasourceRefs dashboard.json);
          message = "Grafana dashboard ${dashboard.name} queries a datasource this host does not provision";
        }
        {
          assertion =
            (builtins.sort builtins.lessThan (elementRefs dashboard.json))
            == (builtins.sort builtins.lessThan names);
          message = "Grafana dashboard ${dashboard.name} has layout references that do not match its elements";
        }
        {
          assertion = ids == lib.unique ids;
          message = "Grafana dashboard ${dashboard.name} has duplicate panel ids";
        }
        {
          assertion =
            builtins.all (name: ("panel-" + toString (elements.${name}.spec.id or null)) == name)
            names;
          message = "Grafana dashboard ${dashboard.name} has element keys that are not panel-<id>";
        }
      ]
    )
    grafanaDashboards
    ++ [
      {
        assertion = (map dashboardUid grafanaDashboards) == lib.unique (map dashboardUid grafanaDashboards);
        message = "Grafana dashboards must have unique UIDs";
      }
    ];
in {
  options.modules.system.homelab.monitoring = {
    enable = lib.mkEnableOption "Prometheus + node_exporter + Grafana monitoring stack";
    grafanaPort = lib.mkOption {
      type = lib.types.port;
      default = inputs.self.lib.homelabPorts.grafana;
      description = "Grafana HTTP port (default 3001 to avoid conflict with AdGuard Home on 3000)";
    };
    prometheusPort = lib.mkOption {
      type = lib.types.port;
      default = 9090;
      description = "Prometheus HTTP port (localhost only)";
    };
    prometheusHttpsPort = lib.mkOption {
      type = lib.types.port;
      default = 8446;
      description = "Tailscale Serve HTTPS port terminating TLS for the Prometheus UI";
    };
    nodeExporterPort = lib.mkOption {
      type = lib.types.port;
      default = 9100;
      description = "Node exporter metrics port (localhost only)";
    };
    alerting = {
      enable = lib.mkEnableOption "Prometheus alert rules delivered through Alertmanager and alertmanager-ntfy";
      opencodeWebHealth = lib.mkEnableOption "OpenCode shared-server restart and OOM alerts";
      ruleGroups = lib.mkOption {
        type = lib.types.listOf lib.types.anything;
        default = [];
        description = ''
          Generated Prometheus alert rule groups. The same value is serialized
          into services.prometheus.rules; it is exposed here so the monitoring
          test can assert rule integrity structurally instead of parsing the
          rendered YAML.
        '';
      };
    };
    fritzbox = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = ''
          Monitor a Fritz!Box router via the fritz exporter (scrape job,
          WAN-down alert rule, and fritzbox/password secret). Disable on
          hosts without a Fritz!Box on the LAN.
        '';
      };
    };
    wallPower = {
      plugs = lib.mkOption {
        type = lib.types.attrsOf lib.types.str;
        default = {};
        example = {
          m920q = "192.168.178.21";
          desktop = "192.168.178.22";
        };
        description = ''
          Shelly wall-power plugs to scrape through the json exporter, as
          name to LAN-IP pairs (static address set on the plug, cloud
          disabled). Feeds the wall-power side of the power benchmark; CPU/GPU
          series stay with the node exporter. Empty until the plugs are
          provisioned, which disables the json exporter and the wall-power job
          entirely.
        '';
      };
    };
  };

  config = mkIf cfg.enable {
    assertions =
      [
        {
          assertion = cfg.grafanaPort != cfg.prometheusPort;
          message = "Grafana and Prometheus must use different ports";
        }
        {
          assertion = cfg.grafanaPort != cfg.nodeExporterPort;
          message = "Grafana and node_exporter must use different ports";
        }
        {
          assertion = cfg.prometheusPort != cfg.nodeExporterPort;
          message = "Prometheus and node_exporter must use different ports";
        }
        {
          assertion =
            !hl.adguardhome.enable
            || cfg.grafanaPort != hl.adguardhome.port;
          message = "When AdGuard Home is enabled, Grafana port must differ from AdGuard admin port";
        }
        {
          assertion =
            cfg.prometheusHttpsPort
            != hl.zellijWeb.httpsPort
            && cfg.prometheusHttpsPort != hl.opencodeWeb.httpsPort
            && cfg.prometheusHttpsPort != hl.homepage.httpsPort;
          message = "modules.system.homelab.monitoring.prometheusHttpsPort must differ from the zellij-web, opencode-web and homepage Tailscale Serve ports";
        }
      ]
      ++ dashboardAssertions;

    services.prometheus = {
      enable = true;
      port = cfg.prometheusPort;
      listenAddress = "127.0.0.1";
      retentionTime = "14d";

      extraFlags =
        [
          "--storage.tsdb.wal-compression"
        ]
        # external-url carries no path prefix ("/"), so handlers stay
        # exactly where they are: loopback probes, the Grafana datasource
        # and the Homepage widget keep hitting /api/v1 and /-/healthy
        # directly. Only link generation changes - the UI's / -> /query
        # redirect gains the https Serve URL, because a plain-http redirect
        # to a Serve port is answered with 400.
        ++ lib.optional hl.caddyProxy.enable "--web.external-url=https://${hl.caddyProxy.tailnetDomain}:${toString cfg.prometheusHttpsPort}/";

      globalConfig = {
        scrape_interval = "30s";
      };

      exporters.node = {
        enable = true;
        port = cfg.nodeExporterPort;
        enabledCollectors = [
          "systemd"
          "processes"
          "filesystem"
          "diskstats"
          "netdev"
          "meminfo"
          "loadavg"
          "zfs"
          "hwmon"
          "thermal_zone"
        ];
        # zfs/diskstats collectors do not expose per-pool free space or
        # determinate-nixd GC activity; the health-check (maintenance.nix)
        # writes those as Prometheus textfile metrics into this directory.
        extraFlags = [
          "--collector.textfile.directory=${textfileDirectory}"
        ];
      };
      # SMART telemetry for the three m920q drives. The backup SSD needs the
      # sntasmedia device type: its bridge hides the ATA/normal SAT health log
      # but exposes the full NVMe SMART/Health log through that path (percentage
      # used, available spare, media errors, temperature). The wrapper strips
      # only the unsupported NVMe error-log read, which would otherwise make
      # the exporter discard the whole JSON. Devices are pinned by by-id path
      # because autodiscovery would open the USB bridge with the wrong type,
      # and a replaced disk then fails visibly here instead of silently
      # reappearing under a new /dev/sdX. 5m is the poll interval: wear and
      # media-error counters move over months. The module runs the exporter
      # with the device capabilities and udev ACL, not as root.
      exporters.smartctl = {
        enable = true;
        listenAddress = "127.0.0.1";
        maxInterval = "5m";
        extraFlags = ["--smartctl.path=${smartctlWrapper}"];
        devices = [
          "/dev/disk/by-id/ata-WD_Green_2.5_2TB_24254H4A0P12"
          "/dev/disk/by-id/nvme-SAMSUNG_MZVPW256HEGL-000H1_S34ENB0K311982"
          "/dev/disk/by-id/usb-Micron_CT4000X10PROSSD9_2419E8CE9042-0:0;sntasmedia"
        ];
      };
      exporters.fritz = mkIf cfg.fritzbox.enable {
        enable = true;
        port = 9787;
        listenAddress = "127.0.0.1";
        settings.devices = [
          {
            name = "Fritz!Box 4050";
            # Direct LAN IP — more reliable than fritz.box DNS
            hostname = "192.168.178.1";
            username = "prometheus";
            password_file = config.sops.secrets."fritzbox/password".path;
          }
        ];
      };
      # Local JSON scraping for the Shelly wall-power plugs (apower /
      # aenergy.total over LAN RPC). Only runs once plugs are configured.
      exporters.json = mkIf hasWallPlugs {
        enable = true;
        port = 7979;
        configFile = shellyConfig;
      };

      scrapeConfigs = let
        # Derived from the probes below so the job gate cannot drift from them.
        hasAppTargets = blackboxProbes != [];
        # One static_config per service so each probe carries an "app" label:
        # the relabeling below sets instance to the probed URL, which contains
        # no service name, so alert rules must select by label instead of
        # matching on the URL.
        #
        # Immich >=3.x moved server-info endpoints under /api/server;
        # /api/server/ping is its unauthenticated liveness check. (Immich 3.x
        # also serves app metrics on a dedicated port, not /metrics on this
        # one — the HTTP probe is the only Immich signal scraped here.)
        blackboxProbes =
          lib.optionals hl.immich.enable [
            {
              targets = ["http://127.0.0.1:${toString hl.immich.port}/api/server/ping"];
              labels.app = "immich";
              labels.host = localHost;
            }
          ]
          ++ lib.optionals hl.nextcloud.enable [
            {
              targets = ["http://127.0.0.1:${toString hl.nextcloud.port}/status.php"];
              labels.app = "nextcloud";
              labels.host = localHost;
            }
          ]
          ++ lib.optionals hl.rustical.enable [
            {
              # /ping is the unauthenticated liveness endpoint; probed on the
              # loopback port rather than through Caddy.
              targets = ["http://127.0.0.1:${toString hl.rustical.port}/ping"];
              labels.app = "rustical";
              labels.host = localHost;
            }
          ]
          ++ lib.optionals hl.jellyfin.enable [
            {
              # /health returns 200 once the server is up, independent of auth.
              targets = ["http://127.0.0.1:8096/health"];
              labels.app = "jellyfin";
              labels.host = localHost;
            }
          ]
          ++ lib.optionals hl.navidrome.enable [
            {
              # Probe the prefixed SPA path, not the Subsonic API: navidrome
              # answers /rest/ping.view with HTTP 200 but logs a warning for
              # every unauthenticated call (missing parameter 'u', then invalid
              # login), and it has no unauthenticated health endpoint. The
              # prefixed path still pins the BaseURL clients must use - with
              # BaseURL unset this path 302s into the root SPA and the probe
              # fails, which is the outage the phone sees.
              targets = [
                "http://127.0.0.1:${toString hl.navidrome.port}/navidrome/app/"
              ];
              labels.app = "navidrome";
              labels.host = localHost;
            }
          ]
          ++ lib.optionals hl.vaultwarden.enable [
            {
              # /alive is the unauthenticated liveness endpoint; probed on the
              # Rocket loopback port, not through the Tailscale Serve front.
              targets = ["http://127.0.0.1:${toString config.services.vaultwarden.config.ROCKET_PORT}/alive"];
              labels.app = "vaultwarden";
              labels.host = localHost;
            }
          ]
          ++ lib.optionals smartHomeProbes [
            {
              # The frontend listens only after herdsman reaches the
              # coordinator and the MQTT connection is up, so the probe
              # reports the whole bridge, not just the UI.
              targets = ["http://127.0.0.1:${toString smartHome.frontendPort}/"];
              labels.app = "zigbee2mqtt";
              labels.host = localHost;
            }
          ];
      in
        [
          {
            job_name = "node";
            scrape_interval = "30s";
            static_configs = [
              {
                targets = ["127.0.0.1:${toString cfg.nodeExporterPort}"];
                labels.host = localHost;
              }
            ];
          }
          {
            # The desktop host's node exporter over the LAN. A separate job
            # from "node" on purpose: the desktop is regularly powered off, and
            # NodeExporterDown selects job="node" — an intentional off is not
            # an incident and must not page.
            job_name = "node-desktop";
            scrape_interval = "30s";
            static_configs = [
              {
                targets = ["${inputs.self.lib.hosts.desktop.ip}:9100"];
                labels.host = "desktop";
              }
            ];
          }
          {
            job_name = "postgres";
            scrape_interval = "30s";
            static_configs = [
              {
                targets = [
                  "127.0.0.1:${toString config.services.prometheus.exporters.postgres.port}"
                ];
                labels.host = localHost;
              }
            ];
          }
          {
            # The exporter caches one smartctl poll per 5m; a faster scrape
            # would only duplicate the same samples.
            job_name = "smartctl";
            scrape_interval = "5m";
            static_configs = [
              {
                targets = [
                  "127.0.0.1:${toString config.services.prometheus.exporters.smartctl.port}"
                ];
                labels.host = localHost;
              }
            ];
            metric_relabel_configs = [
              {
                # The SM2320 bridge reports 0xFFFF for the NVMe media-error
                # counter while its error log is empty and health passes; keep
                # the sentinel out of the dashboard instead of charting 65,535
                # phantom errors. The drive's ATA pending/uncorrectable
                # attributes stay covered by smartd's SAT view.
                source_labels = ["__name__" "device"];
                regex = "smartctl_device_media_errors;usb-Micron_CT4000X10PROSSD9.*";
                action = "drop";
              }
            ];
          }
          {
            # The desktop's internal NVMe drives over the LAN. A separate job
            # from "smartctl" on purpose: the PC is off most of the time, so
            # SmartExporterDown selects only the m920q job, and the desktop's
            # exporter rule guards on node-desktop being up.
            job_name = "smartctl-desktop";
            scrape_interval = "5m";
            static_configs = [
              {
                targets = ["${inputs.self.lib.hosts.desktop.ip}:9633"];
                labels.host = "desktop";
              }
            ];
          }
        ]
        ++ lib.optionals (config.services.comin.enable or false) [
          {
            # comin's deployment status: the running commit, whether the last
            # deployment/eval/fetch failed, and whether a reboot is pending.
            # Served as plain HTTP on loopback only.
            job_name = "comin";
            scrape_interval = "60s";
            static_configs = [
              {
                targets = ["127.0.0.1:4243"];
                labels.host = localHost;
              }
            ];
          }
        ]
        ++ lib.optionals (config.services.vitals.enable or false) [
          {
            # vitals-daemon runs as a per-user service on loopback with no
            # NixOS option to move its port (default 8080, from its own
            # config.toml), so the address is pinned here. Scraped only where
            # the daemon is enabled; Prometheus reaches the user daemon over
            # loopback regardless of which user manager owns it.
            job_name = "vitals";
            scrape_interval = "30s";
            static_configs = [
              {
                targets = ["127.0.0.1:8080"];
                labels.host = localHost;
              }
            ];
          }
        ]
        ++ lib.optionals alloyEnabled [
          {
            # Alloy's own pipeline counters: write retries, dropped entries
            # and journal read errors are the only way to tell a silent
            # shipping gap from a quiet host. The HTTP server listens on
            # Alloy's default loopback address, and the logging module does
            # not change it.
            job_name = "alloy";
            scrape_interval = "60s";
            static_configs = [
              {
                targets = ["127.0.0.1:12345"];
                labels.host = localHost;
              }
            ];
          }
        ]
        ++ lib.optionals loggingEnabled [
          {
            # Loki's ingester and request metrics: the self-observability the
            # logs dashboard lacks when a push is rejected or a chunk flush
            # stalls. Scraped on the aggregator only.
            job_name = "loki";
            scrape_interval = "60s";
            static_configs = [
              {
                targets = ["127.0.0.1:${toString hl.logging.lokiPort}"];
                labels.host = localHost;
              }
            ];
          }
        ]
        ++ lib.optionals cfg.fritzbox.enable [
          {
            job_name = "fritz";
            scrape_interval = "60s";
            # Fritz!Box TR-064 queries are slow; 60s prevents overloading the device
            scrape_timeout = "45s";
            static_configs = [
              {
                targets = [
                  "127.0.0.1:${toString config.services.prometheus.exporters.fritz.port}"
                ];
                labels.host = localHost;
              }
            ];
          }
        ]
        ++ lib.optionals hl.adguardhome.enable [
          {
            job_name = "adguard";
            scrape_interval = "60s";
            static_configs = [
              {
                targets = ["127.0.0.1:${toString hl.adguardhome.exporterPort}"];
                labels.host = localHost;
              }
            ];
            metrics_path = "/metrics";
          }
        ]
        ++ lib.optionals hasAppTargets [
          {
            job_name = "blackbox";
            scrape_interval = "60s";
            metrics_path = "/probe";
            params.module = ["http_2xx"];
            static_configs = blackboxProbes;
            relabel_configs = proberRelabel 9115;
          }
        ]
        ++ lib.optionals hl.adguardhome.enable [
          {
            job_name = "blackbox-dns";
            scrape_interval = "30s";
            metrics_path = "/probe";
            params.module = ["dns_udp"];
            static_configs = [
              {
                targets = ["127.0.0.1:53"];
                labels.probe = "adguard-dns";
                labels.host = localHost;
              }
            ];
            relabel_configs = proberRelabel 9115;
          }
        ]
        ++ lib.optionals cfg.fritzbox.enable [
          {
            job_name = "blackbox-icmp";
            scrape_interval = "30s";
            metrics_path = "/probe";
            params.module = ["icmp_wan"];
            static_configs = [
              {
                targets = ["1.1.1.1"];
                labels.probe = "wan";
                labels.host = localHost;
              }
            ];
            relabel_configs = proberRelabel 9115;
          }
        ]
        ++ lib.optionals smartHomeProbes [
          {
            # The coordinator serves its radio as a serial port over TCP; a
            # refused connect is what leaves zigbee2mqtt restart-looping.
            job_name = "blackbox-zigbee";
            scrape_interval = "30s";
            metrics_path = "/probe";
            params.module = ["tcp_connect"];
            static_configs = [
              {
                targets = [(lib.removePrefix "tcp://" smartHome.coordinatorUrl)];
                labels.probe = "zigbee-coordinator";
                labels.host = localHost;
              }
            ];
            relabel_configs = proberRelabel 9115;
          }
        ]
        ++ lib.optionals hasWallPlugs [
          {
            # Shelly plugs over local HTTP RPC: the probe target is the full
            # endpoint URL, fetched by the json exporter through the prober
            # relabels above. The "plug" label names the measured machine
            # (name from the wallPower.plugs attribute).
            job_name = "wall-power";
            scrape_interval = "30s";
            metrics_path = "/probe";
            static_configs =
              lib.mapAttrsToList (name: ip: {
                targets = ["http://${ip}/rpc/Switch.GetStatus?id=0"];
                labels.plug = name;
                labels.host = localHost;
              })
              cfg.wallPower.plugs;
            relabel_configs = proberRelabel config.services.prometheus.exporters.json.port;
          }
        ];
    };

    services.prometheus.exporters.blackbox = {
      enable = true;
      configFile = blackboxConfig;
    };

    # energy_uj ships 0400 root-only (CVE-2020-8694) while the node exporter
    # runs unprivileged, and the powercap zone registers after
    # systemd-tmpfiles-setup has already run, so a tmpfiles chmod is a per-boot
    # race (this host has lost it). The udev add event fires exactly when the
    # zone appears; the KERNEL glob skips the parent intel-rapl device, which
    # has no energy_uj. Activates the built-in rapl collector
    # (node_rapl_package_joules_total: package/core/dram/uncore on Intel,
    # package-0/core on AMD).
    services.udev.extraRules = ''
      ACTION=="add", SUBSYSTEM=="powercap", KERNEL=="*:*", RUN+="${pkgs.coreutils}/bin/chmod 0444 /sys/class/powercap/%k/energy_uj"
    '';

    # Postgres is only deployed as Nextcloud's database backend; scrape the
    # exporter (and alert on it) only when that stack exists.
    services.prometheus.exporters.postgres = mkIf hl.nextcloud.enable {
      enable = true;
      runAsLocalSuperUser = true;
    };

    # The Fritz exporter opens a TCP connection to the router (192.168.178.1)
    # on start, and Alertmanager resolves a private advertise address for its
    # gossip mesh. Both need the LAN. Ordering after network-online.target is
    # not sufficient on its own: that target carries only Wants= (not
    # Requires=), so it also activates when systemd-networkd-wait-online times
    # out, and these units then start against a dead network. The restart
    # budget is what carries them across the outage, so it is sized for a slow
    # boot rather than a permanent outage: the nixpkgs defaults (RestartSec
    # 100ms, five restarts per 10s) exhaust in under a second, while 60
    # attempts at 10s give ten minutes of cover and still exhaust on
    # start-limit-hit when the failure is not transient, keeping a real
    # breakage visible to `systemctl is-failed` and vitals.
    systemd.services.prometheus-fritz-exporter = mkIf cfg.fritzbox.enable {
      after = ["network-online.target"];
      wants = ["network-online.target"];
      serviceConfig.RestartSec = "10s";
      unitConfig.StartLimitBurst = 60;
      unitConfig.StartLimitIntervalSec = 900;
    };

    # A cleared Zigbee2MQTT database leaves the bridge healthy and every light
    # unavailable; the raw device count makes that collapse alertable without
    # scraping Home Assistant.
    systemd.services.zigbee2mqtt-device-count = mkIf smartHomeProbes {
      description = "Export the Zigbee2MQTT device count as a Prometheus textfile metric";
      after = ["zigbee2mqtt.service"];
      unitConfig.RequiresMountsFor = "/var/lib/zigbee2mqtt";
      serviceConfig = {
        Type = "oneshot";
        ProtectSystem = "strict";
        ReadWritePaths = [textfileDirectory];
      };
      script = ''
        set -eu
        db=/var/lib/zigbee2mqtt/database.db
        declared=/var/lib/zigbee2mqtt/devices.yaml
        devices=$(${pkgs.gnugrep}/bin/grep -Ec '"type":"(Router|EndDevice)"' "$db" 2>/dev/null || true)
        expected=$(${pkgs.gnugrep}/bin/grep -cE "^'0x[0-9a-f]+':" "$declared" 2>/dev/null || true)
        : "''${devices:=0}"
        : "''${expected:=0}"
        tmp=$(${pkgs.coreutils}/bin/mktemp "${textfileDirectory}/.zigbee2mqtt.XXXXXX")
        {
          echo "# HELP zigbee2mqtt_devices Devices in the Zigbee2MQTT database"
          echo "# TYPE zigbee2mqtt_devices gauge"
          echo "zigbee2mqtt_devices $devices"
          echo "# HELP zigbee2mqtt_devices_expected Device entries in devices.yaml"
          echo "# TYPE zigbee2mqtt_devices_expected gauge"
          echo "zigbee2mqtt_devices_expected $expected"
        } >"$tmp"
        ${pkgs.coreutils}/bin/chmod 0644 "$tmp"
        ${pkgs.coreutils}/bin/mv "$tmp" "${textfileDirectory}/zigbee2mqtt.prom"
      '';
    };

    systemd.timers.zigbee2mqtt-device-count = mkIf smartHomeProbes {
      wantedBy = ["timers.target"];
      timerConfig = {
        OnBootSec = "2min";
        OnUnitActiveSec = "5min";
      };
    };

    systemd.services.alertmanager = mkIf cfg.alerting.enable {
      serviceConfig.RestartSec = "10s";
      unitConfig.StartLimitBurst = 60;
      unitConfig.StartLimitIntervalSec = 900;
    };

    services.grafana = {
      enable = true;
      settings = {
        server =
          {
            http_addr = "127.0.0.1";
            http_port = cfg.grafanaPort;
            domain = "m920q";
          }
          # Sub-path serving mirrors the Caddy route: Grafana mounts its app at
          # /grafana and the tailnet URL is canonical for redirects and assets.
          # Without the proxy route Grafana keeps serving from the root path.
          # Sub-path serving mirrors the path-routed Caddy layout; when a
          # publicDomain is set each service owns a hostname and Grafana
          # serves from the root instead.
          // lib.optionalAttrs (hl.caddyProxy.enable && hl.caddyProxy.grafana) (
            if hl.caddyProxy.publicDomain != null
            then {
              root_url = "https://grafana.${hl.caddyProxy.publicDomain}";
              serve_from_sub_path = false;
            }
            else {
              root_url = "https://${hl.caddyProxy.tailnetDomain}/grafana";
              serve_from_sub_path = true;
            }
          );
        security = {
          admin_user = "admin";
          admin_password = "$__env{GF_SECURITY_ADMIN_PASSWORD}";
          secret_key = "$__file{${config.sops.secrets."grafana/secret-key".path}}";
        };
        # Alerting runs in Prometheus and Alertmanager. Grafana's unified
        # alerting still evaluated the rules left in its database and logged
        # scheduler errors on start-up, so the subsystem stays off.
        unified_alerting.enabled = false;
        # Grafana 13.3.0's search manifest watcher logs a zero-manifest warning
        # pair on every poll on installs that publish no app manifests, which
        # is a normal state here; upstream grafana/grafana#137058 fixed the
        # logging after 13.3.0, so this filter goes away with that release.
        log.filters = "search-manifest-watcher:error";
      };
      provision = {
        enable = true;
        datasources.settings.datasources =
          [
            {
              name = "Prometheus";
              type = "prometheus";
              uid = "prometheus";
              url = "http://127.0.0.1:${toString cfg.prometheusPort}";
              isDefault = true;
            }
          ]
          # Loki log store (logging.nix). Loopback URL: Grafana and Loki share
          # the aggregator host. uid matches the logs dashboard.
          ++ lib.optionals loggingEnabled [
            {
              name = "Loki";
              type = "loki";
              uid = "loki";
              url = "http://127.0.0.1:${toString hl.logging.lokiPort}";
            }
          ]
          # Garmin health metrics (InfluxDB 1.x, InfluxQL). Only present when
          # the garmin module is enabled; uid matches the dashboard JSON.
          ++ lib.optionals hl.garmin.enable [
            {
              name = "Garmin-InfluxDB";
              type = "influxdb";
              uid = "garmin_influxdb";
              url = "http://127.0.0.1:${toString hl.garmin.influxPort}";
              isDefault = false;
              # Top-level user (v1 datasource model), same account garmin.nix
              # creates with CREATE USER. Without it Grafana sends only the
              # password and InfluxDB rejects every query with
              # "unable to parse authentication credentials".
              user = "garmin";
              jsonData = {
                dbName = "GarminStats";
                httpMode = "GET";
              };
              secureJsonData.password = "$__file{${config.sops.secrets."garmin/influx-user-password".path}}";
            }
          ];

        dashboards.settings.providers =
          [
            {
              name = "fritz";
              type = "file";
              disableDeletion = true;
              options.path = dashboardProviderPath "fritz" ./fritz-dashboard.json;
            }
            {
              # Per-host vitals health and the current comin deployment status.
              # Always provisioned: the vitals panels stay empty on hosts
              # without the daemon, the comin panels on hosts without comin.
              name = "config-health";
              type = "file";
              disableDeletion = true;
              options.path = dashboardProviderPath "config-health" ./config-health-dashboard.json;
            }
            {
              # Wall power at the plugs plus the CPU/GPU series that attribute
              # it. Always provisioned: the attribution panels fill from the
              # node exporters, the wall panels once wallPower.plugs is set.
              name = "power";
              type = "file";
              disableDeletion = true;
              options.path = dashboardProviderPath "power" ./power-dashboard.json;
            }
            {
              # SMART health, wear, media errors and temperature from the
              # smartctl exporter. The panels stay empty on hosts without the
              # exporter; the dashboard is the deep dive behind the Drives
              # Homepage card.
              name = "drives";
              type = "file";
              disableDeletion = true;
              options.path = dashboardProviderPath "drives" ./drives-dashboard.json;
            }
          ]
          # Journald logs shipped by Alloy and stored in Loki (logging.nix).
          # Only provisioned where Loki runs: the panels query the Loki
          # datasource, which exists only there.
          ++ lib.optionals loggingEnabled [
            {
              name = "logs";
              type = "file";
              disableDeletion = true;
              options.path = dashboardProviderPath "logs" ./logs-dashboard.json;
            }
          ]
          ++ lib.optionals hl.garmin.enable [
            {
              name = "garmin";
              type = "file";
              disableDeletion = true;
              options.path = dashboardProviderPath "garmin" ./garmin-dashboard.json;
            }
          ];
      };
    };

    # Alerting: Prometheus evaluates the rules, Alertmanager groups, dedups and
    # re-notifies them, and alertmanager-ntfy delivers each alert to the local
    # ntfy topic. Grafana keeps its dashboards and datasources only; its
    # unified alerting (query/reduce/threshold pipeline and provisioned
    # webhook payload) is gone.
    modules.system.homelab.monitoring.alerting.ruleGroups =
      mkIf cfg.alerting.enable homelabGroups;

    services.prometheus.globalConfig.evaluation_interval = "1m";

    # nixpkgs' lib.generators.toYAML is an alias of toJSON, so the rule file
    # is JSON. Prometheus (yaml.v3) accepts JSON, and services.prometheus.rules
    # is promtool-checked at build time, so a malformed rule fails the build.
    services.prometheus.rules = mkIf cfg.alerting.enable [
      (lib.generators.toYAML {} {
        groups = homelabGroups;
      })
    ];

    services.prometheus.alertmanagers = mkIf cfg.alerting.enable [
      {
        static_configs = [
          {
            targets = ["127.0.0.1:9093"];
          }
        ];
      }
    ];

    services.prometheus.alertmanager = mkIf cfg.alerting.enable {
      enable = true;
      listenAddress = "127.0.0.1";
      # The BackupNeverSucceeded route repeats weekly (168h), which outlives
      # Alertmanager's default 120h data retention and logs a startup warning.
      # 336h keeps the alert state across two repeat intervals.
      extraFlags = ["--data.retention=336h"];
      configuration = {
        route = {
          receiver = "ntfy";
          # One notification per alert, grouped by rule and host. group_wait
          # coalesces a burst; repeat_interval bounds how often a still-firing
          # alert re-notifies.
          group_by = ["alertname" "host"];
          group_wait = "30s";
          group_interval = "5m";
          repeat_interval = "4h";
          routes = [
            {
              # A route that never succeeded needs a config fix, not another
              # page; remind weekly instead of every four hours.
              matchers = ["alertname=BackupNeverSucceeded"];
              repeat_interval = "168h";
            }
            {
              # Wear is a planning signal, not an incident; a weekly reminder
              # is enough until the drive is replaced.
              matchers = ["alertname=~\"SmartNvmeWearHigh|SmartSataWearHigh\""];
              repeat_interval = "168h";
            }
          ];
        };
        # A parent failure makes its dependents fail by construction, so their
        # alerts are the same incident seen twice. Inhibit the downstream
        # alert while the parent is firing; `equal = ["host"]` keeps one host's
        # outage from silencing another's independent failure.
        inhibit_rules = [
          {
            source_matchers = ["alertname=ZigbeeCoordinatorDown"];
            target_matchers = ["alertname=~\"Zigbee2MQTTDown|ZigbeeDevicesMissing\""];
            equal = ["host"];
          }
          {
            source_matchers = ["alertname=WanUnreachable"];
            target_matchers = ["alertname=WanHighLatency"];
            equal = ["host"];
          }
          {
            source_matchers = ["alertname=AdGuardDown"];
            target_matchers = ["alertname=DnsResolutionFailed"];
            equal = ["host"];
          }
        ];
        receivers = [
          {
            name = "ntfy";
            webhook_configs = [
              {
                url = "http://127.0.0.1:8000/hook";
                send_resolved = true;
              }
            ];
          }
        ];
      };
    };

    # alertmanager-ntfy sends one ntfy message per alert. Priority comes
    # verbatim from the alert's `priority` label (ntfy names, set by the rule
    # groups); the title names the source host; tapping opens the Prometheus
    # expression that fired.
    services.prometheus.alertmanager-ntfy = mkIf cfg.alerting.enable {
      enable = true;
      settings = {
        http.addr = "127.0.0.1:8000";
        ntfy = {
          baseurl = "http://127.0.0.1:2586";
          notification = {
            topic = "homelab-alerts";
            priority = ''status == "resolved" ? "default" : alert.labels.priority'';
            tags = [
              {
                tag = "rotating_light";
                condition = ''status == "firing"'';
              }
              {
                tag = "white_check_mark";
                condition = ''status == "resolved"'';
              }
            ];
            templates = {
              title = ''{{ if eq .Status "resolved" }}Resolved: {{ end }}{{ index .Labels "alertname" }} on {{ index .Labels "host" }}'';
              description = ''{{ index .Annotations "description" }}'';
              headers = {
                "X-Click" = "{{ .GeneratorURL }}";
                "X-Markdown" = "yes";
              };
            };
          };
        };
      };
    };

    sops.secrets =
      {
        "grafana/admin-password".owner = "grafana";
        "grafana/secret-key".owner = "grafana";
      }
      // lib.optionalAttrs cfg.fritzbox.enable {
        "fritzbox/password".owner = "fritz-exporter";
      }
      // lib.optionalAttrs hl.garmin.enable {
        # Grafana reads the InfluxDB user password via $__file{}.
        "garmin/influx-user-password".owner = "grafana";
      }
      // lib.optionalAttrs hl.garmin.calendar.enable {
        # Bearer token the calendar-sync script uses against the annotation API.
        "grafana/calendar-annotation-token".owner = "garmin-fetch";
      };
    sops.templates."grafana-env" = {
      content = "GF_SECURITY_ADMIN_PASSWORD=${config.sops.placeholder."grafana/admin-password"}";
      owner = "grafana";
    };

    systemd.services.grafana = {
      after = ["prometheus.service"];
      wants = ["prometheus.service"];
      unitConfig = {
        StartLimitBurst = 10;
        StartLimitIntervalSec = 60;
      };
      # No readiness gate on Prometheus: upstream Grafana provisions
      # datasources lazily (on first query), so a Prometheus outage must not
      # hold Grafana down in a boot restart loop.
      serviceConfig = {
        EnvironmentFile = config.sops.templates."grafana-env".path;
        RestartSec = "5s";
      };
    };

    # The Prometheus UI is root-absolute (/api/v1, / -> /query redirect), so
    # a path-stripping route cannot front it; like zellij-web, opencode-web
    # and homepage it gets its own Tailscale Serve port that terminates TLS
    # with the node certificate and needs no firewall change. The gate
    # mirrors the other serve units: without caddyProxy.tailnetDomain there
    # is no tailnet name to serve on.
    systemd.services.tailscale-serve-prometheus = mkIf hl.caddyProxy.enable (tailscaleServe {
      name = "tailscale-serve-prometheus";
      description = "Expose Prometheus UI via Tailscale Serve";
      httpsPort = cfg.prometheusHttpsPort;
      upstreamPort = cfg.prometheusPort;
      after = ["prometheus.service"];
      wants = ["prometheus.service"];
    });

    users.groups.netdev = {};

    # Textfile metrics (written by the maintenance health-check) live on /per
    # so GC-cadence history survives reboots.
    environment.persistence."/per".directories = [
      {
        directory = textfileDirectory;
        user = "node-exporter";
        group = "node-exporter";
        mode = "0755";
      }
      {
        directory = "/var/lib/grafana";
        user = "grafana";
        group = "grafana";
        mode = "0700";
      }
      {
        directory = "/var/lib/prometheus2";
        user = "prometheus";
        group = "prometheus";
        mode = "0700";
      }
    ];

    # Grafana stays on loopback: the Caddy /grafana route and the Homepage
    # widget both reach it through 127.0.0.1, and the LAN has no direct port.
  };
}
