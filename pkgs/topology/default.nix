{
  lib,
  d2,
  runCommand,
  writeText,
  m920qConfig,
}: let
  hl = m920qConfig.modules.system.homelab;

  # Palette shared with the Homepage glass theme. D2's default bright fills
  # read as a decade-old dashboard next to the slate/amber page, so the graph
  # uses dark fills and accent strokes instead.
  palette = {
    ink = "#e2e8f0";
    muted = "#94a3b8";
    panel = "#1e293b";
    panel-deep = "#0f172a";
    line = "#334155";
    accent = "#f59e0b";
    dns = "#38bdf8";
    media = "#a78bfa";
    storage = "#34d399";
    monitoring = "#f59e0b";
    notifications = "#818cf8";
    terminal = "#22d3ee";
  };

  # Service attributes: name → { label, port, cat, color, caddy }
  # Port values come from the NixOS config options where available;
  # hardcoded for services without a configurable port.
  svcDefs = {
    adguardhome = {
      label = "AdGuard Home";
      port = hl.adguardhome.port;
      cat = "DNS";
      color = palette.dns;
      caddy = "adguard";
    };
    immich = {
      label = "Immich";
      port = hl.immich.port;
      cat = "Media";
      color = palette.media;
      caddy = null;
    };
    nextcloud = {
      label = "Nextcloud";
      port = hl.nextcloud.port;
      cat = "Storage";
      color = palette.storage;
      caddy = "nextcloud";
    };
    navidrome = {
      label = "Navidrome";
      port = hl.navidrome.port;
      cat = "Media";
      color = palette.media;
      caddy = "navidrome";
    };
    monitoring = {
      label = "Grafana";
      port = hl.monitoring.grafanaPort;
      cat = "Monitoring";
      color = palette.monitoring;
      caddy = "grafana";
    };
    ntfy = {
      label = "ntfy.sh";
      port = 2586;
      cat = "Notifications";
      color = palette.notifications;
      caddy = null;
    };
    zellijWeb = {
      label = "Zellij Web";
      port = hl.zellijWeb.port;
      cat = "Terminal";
      color = palette.terminal;
      caddy = null;
    };
  };

  enabled = lib.filterAttrs (n: _: hl.${n}.enable or false) svcDefs;

  # D2: nested service nodes inside the m920q container
  svcNodes = lib.concatStringsSep "\n" (lib.mapAttrsToList (n: s: ''
      ${n}: ${s.label} {
        style.fill: "${palette.panel}"
        style.stroke: "${s.color}"
        style.stroke-width: 2
        style.font-color: "${palette.ink}"
        style.border-radius: 10
        label: "${s.label}\n:${toString s.port}"
      }
    '')
    enabled);

  # D2: caddy route edges (conditional on caddyProxy + per-service toggle)
  caddyEdges = lib.concatStringsSep "\n" (lib.mapAttrsToList (
      n: s:
        lib.optionalString
        (s.caddy != null && hl.caddyProxy.enable && (hl.caddyProxy.${n} or false))
        ''
          caddy -> m920q.${n}: "/${s.caddy}"
        ''
    )
    enabled);

  # D2: monitoring scrape edges
  monitoringEdges = lib.optionalString hl.monitoring.enable ''
    prometheus -> m920q.node_exporter: scrape
    prometheus -> m920q.postgres_exporter: scrape
  '';

  d2Text = ''
      vars: {
        d2-config: {
          theme-overrides: {
            N7: "transparent"
            B1: "#475569"
            B2: "#475569"
          }
        }
      }

      direction: down

      internet: Internet {
        shape: cloud
        style.fill: "${palette.panel}"
        style.stroke: "${palette.muted}"
        style.stroke-width: 2
        style.font-color: "${palette.ink}"
      }

      fritzbox: Fritz!Box 4050 {
        shape: rectangle
        style.fill: "${palette.panel}"
        style.stroke: "${palette.accent}"
        style.stroke-width: 2
        style.font-color: "${palette.ink}"
        style.border-radius: 14
        label: "Fritz!Box 4050\n192.168.178.1"
      }

      m920q: M920q Homelab {
        shape: rectangle
        style.fill: "${palette.panel-deep}"
        style.stroke: "${palette.dns}"
        style.stroke-width: 2
        style.font-color: "${palette.ink}"
        style.border-radius: 18
        label: "M920q Homelab\n192.168.178.2"
      ${svcNodes}
      }

      desktop: Desktop {
        shape: rectangle
        style.fill: "${palette.panel}"
        style.stroke: "${palette.storage}"
        style.stroke-width: 2
        style.font-color: "${palette.ink}"
        style.border-radius: 14
        label: "Desktop\n192.168.178.3"
      }

      tailscale: Tailscale {
        shape: cloud
        style.fill: "${palette.panel}"
        style.stroke: "${palette.notifications}"
        style.stroke-width: 2
        style.font-color: "${palette.ink}"
      }
    ${lib.optionalString hl.caddyProxy.enable ''
      caddy: Caddy {
        shape: hexagon
        style.fill: "${palette.panel}"
        style.stroke: "${palette.accent}"
        style.stroke-width: 2
        style.font-color: "${palette.ink}"
        style.border-radius: 10
        label: "Caddy\n${hl.caddyProxy.tailnetDomain}"
      }
    ''}
    ${lib.optionalString hl.monitoring.enable ''
      prometheus: Prometheus {
        shape: circle
        style.fill: "${palette.panel}"
        style.stroke: "#fb923c"
        style.stroke-width: 2
        style.font-color: "${palette.ink}"
        label: "Prometheus\n:9090"
      }
    ''}

      internet -> fritzbox: WAN
      fritzbox -> m920q: LAN
      fritzbox -> desktop: LAN
      m920q -> desktop: "SSH"
      tailscale -> m920q: tailnet
      tailscale -> desktop: tailnet
    ${caddyEdges}
    ${monitoringEdges}
  '';

  d2File = writeText "topology.d2" d2Text;

  # One card per enabled service, grouped by the inventory category. The page
  # is static: the services are tailnet-only, so the cards show the port
  # instead of linking to something a public visitor cannot reach.
  grouped = lib.groupBy (s: s.cat) (lib.attrValues enabled);
  categories = lib.sort (a: b: a < b) (lib.attrNames grouped);

  serviceCard = s: ''
    <article class="service">
      <h3>${s.label}</h3>
      <span class="port">:${toString s.port}</span>
    </article>
  '';

  serviceSection = cat: ''
    <section class="group">
      <h2>${cat}</h2>
      <div class="grid">
        ${lib.concatMapStringsSep "\n" serviceCard grouped.${cat}}
      </div>
    </section>
  '';

  serviceSections = lib.concatMapStringsSep "\n" serviceSection categories;
  serviceCount = toString (lib.length (lib.attrValues enabled));

  htmlContent = ''
    <!doctype html>
    <html lang="en">
    <head>
      <meta charset="utf-8">
      <meta name="viewport" content="width=device-width, initial-scale=1">
      <meta name="color-scheme" content="dark">
      <meta name="description" content="Homelab network topology and service inventory generated from NixOS.">
      <title>Homelab Topology</title>
      <style>
        :root {
          color-scheme: dark;
          --bg-1: #0f172a;
          --bg-2: #1e293b;
          --panel: rgb(15 23 42 / 0.55);
          --panel-hover: rgb(30 41 59 / 0.7);
          --line: rgb(148 163 184 / 0.18);
          --text: #e2e8f0;
          --muted: #94a3b8;
          --accent: #f59e0b;
        }

        * {
          box-sizing: border-box;
        }

        html {
          background: var(--bg-1);
        }

        body {
          margin: 0;
          min-height: 100vh;
          color: var(--text);
          font-family: ui-sans-serif, system-ui, -apple-system, "Segoe UI", sans-serif;
          font-size: 16px;
          line-height: 1.5;
          background: linear-gradient(160deg, var(--bg-1) 0%, var(--bg-2) 45%, var(--bg-1) 100%);
          background-attachment: fixed;
        }

        body::before {
          content: "";
          position: fixed;
          inset: 0;
          pointer-events: none;
          background: radial-gradient(ellipse at center, transparent 35%, rgb(2 6 23 / 0.3) 100%);
        }

        main {
          position: relative;
          width: min(1180px, 100%);
          margin: 0 auto;
          padding: 56px 24px 40px;
        }

        header {
          max-width: 720px;
          margin-bottom: 28px;
        }

        .eyebrow {
          margin: 0 0 8px;
          color: var(--accent);
          font-size: 0.75rem;
          font-weight: 700;
          letter-spacing: 0.12em;
          text-transform: uppercase;
        }

        h1 {
          margin: 0;
          font-size: clamp(2rem, 5vw, 3rem);
          line-height: 1.1;
          letter-spacing: -0.03em;
        }

        .lede {
          margin: 12px 0 0;
          color: var(--muted);
          font-size: 1.05rem;
        }

        .panel,
        .group,
        .service {
          background: var(--panel);
          border: 1px solid var(--line);
          border-radius: 18px;
          backdrop-filter: blur(12px);
        }

        .panel {
          padding: 14px;
          overflow: hidden;
        }

        .panel img {
          display: block;
          width: 100%;
          height: auto;
        }

        .inventory {
          margin-top: 36px;
        }

        .section-head {
          display: flex;
          align-items: baseline;
          justify-content: space-between;
          gap: 16px;
          margin-bottom: 14px;
        }

        .section-head h2 {
          margin: 0;
          font-size: 1.25rem;
        }

        .section-head span {
          color: var(--muted);
          font-size: 0.9rem;
        }

        .group {
          padding: 18px;
          margin-bottom: 14px;
        }

        .group h2 {
          margin: 0 0 12px;
          color: var(--muted);
          font-size: 0.75rem;
          font-weight: 700;
          letter-spacing: 0.12em;
          text-transform: uppercase;
        }

        .grid {
          display: grid;
          grid-template-columns: repeat(auto-fill, minmax(190px, 1fr));
          gap: 10px;
        }

        .service {
          padding: 14px 16px;
          transition: background-color 120ms ease, border-color 120ms ease;
        }

        .service:hover {
          background: var(--panel-hover);
          border-color: rgb(148 163 184 / 0.3);
        }

        .service h3 {
          margin: 0;
          font-size: 0.98rem;
          font-weight: 600;
        }

        .service .port {
          color: var(--accent);
          font-variant-numeric: tabular-nums;
          font-size: 0.9rem;
        }

        footer {
          margin-top: 28px;
          color: var(--muted);
          font-size: 0.85rem;
        }

        @media (max-width: 560px) {
          main {
            padding: 36px 16px 28px;
          }

          .grid {
            grid-template-columns: 1fr 1fr;
          }

          .group {
            padding: 14px;
          }
        }

        @media (max-width: 380px) {
          .grid {
            grid-template-columns: 1fr;
          }
        }
      </style>
    </head>
    <body>
      <main>
        <header>
          <p class="eyebrow">NixOS homelab</p>
          <h1>Topology &amp; services</h1>
          <p class="lede">A static map generated from the m920q configuration.</p>
        </header>

        <section class="panel">
          <img src="topology.svg" alt="Homelab network topology diagram">
        </section>

        <section class="inventory">
          <div class="section-head">
            <h2>Services</h2>
            <span>${serviceCount} enabled</span>
          </div>
          ${serviceSections}
        </section>

        <footer>Generated from the NixOS configuration</footer>
      </main>
    </body>
    </html>
  '';

  htmlFile = writeText "index.html" htmlContent;
in
  runCommand "homelab-topology" {
    nativeBuildInputs = [d2];
    passthru = {inherit d2Text enabled;};
  } ''
    mkdir -p $out
    ${d2}/bin/d2 --layout elk --theme 200 --pad 20 ${d2File} $out/topology.svg
    cp ${htmlFile} $out/index.html
  ''
