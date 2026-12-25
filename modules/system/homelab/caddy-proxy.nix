{
  config,
  inputs,
  lib,
  pkgs,
  ...
}: let
  cfg = config.modules.system.homelab.caddyProxy;
  hl = config.modules.system.homelab;

  # When publicDomain is set every service moves to its own hostname under
  # that apex and the path-routed MagicDNS layout is not rendered at all.
  # The switch is all-or-nothing because service base URLs (Grafana's
  # serve_from_sub_path, Navidrome's BaseURL, Nextcloud's overwritewebroot)
  # are mutually exclusive with prefix routing.
  public = cfg.publicDomain != null;

  # Services the proxy exposes right now: the generated toggle is true and the
  # table row says how to reach them.
  publicServices = lib.filterAttrs (_: s: s.enable) (lib.mapAttrs (name: s: s // {enable = cfg.${name};}) serviceDefs);

  # Path-routed Caddy handle_path block that strips the prefix and
  # reverse-proxies to a local service. Only used in the MagicDNS layout,
  # where all routes live under the single Tailscale-issued hostname.
  mkRoute = path: upstreamPort: ''
    handle_path /${path}* {
      reverse_proxy http://127.0.0.1:${toString upstreamPort}
    }
  '';

  # For services that mount their own sub-path (Grafana with
  # serve_from_sub_path, Navidrome with BaseURL), the prefix must reach
  # the upstream intact because the service generates redirects and asset
  # URLs under it; handle_path would strip it and break those.
  mkKeepRoute = path: upstreamPort: ''
    handle /${path}* {
      reverse_proxy http://127.0.0.1:${toString upstreamPort}
    }
  '';

  # For services that consume the X-Script-Name header instead of serving
  # under their own base path (Calibre-Web's ReverseProxyPrefixFix): the
  # prefix is stripped on the way in and re-declared via the header, so
  # links and redirects the app generates stay under /<path> client-side.
  mkScriptNameRoute = path: upstreamPort: ''
    handle_path /${path}* {
      reverse_proxy http://127.0.0.1:${toString upstreamPort} {
        header_up X-Script-Name /${path}
      }
    }
  '';

  # CalDAV/CardDAV clients and Nextcloud's service discovery probe the
  # .well-known endpoints at the site root; with Nextcloud served under a
  # sub-path these must redirect into it. webfinger/nodeinfo are only served
  # by Nextcloud's front controller, which also answers them with the
  # X-NEXTCLOUD-WELL-KNOWN header the setup check looks for.
  mkWellKnownRedirects = path: ''
    redir /.well-known/carddav ${path}/remote.php/dav permanent
    redir /.well-known/caldav ${path}/remote.php/dav permanent
    redir /.well-known/host-meta ${path}/public.php?service=host-meta permanent
    redir /.well-known/host-meta.json ${path}/public.php?service=host-meta-json permanent
    redir /.well-known/webfinger ${path}/index.php/.well-known/webfinger permanent
    redir /.well-known/nodeinfo ${path}/index.php/.well-known/nodeinfo permanent
  '';

  # The NixOS module's per-vhost default writes access logs to
  # /var/log/caddy, where nothing reads them and Alloy cannot (0600, owned by
  # caddy): stdout puts them in the journal the logging module already ships to
  # Loki. Caddy redacts credential headers (Cookie, Set-Cookie, Authorization,
  # Proxy-Authorization) by default; OAuth codes and share tokens in the query
  # string are not, so drop those keys before encoding. The remaining fields
  # (method, URI, host, status, duration, remote IP, user agent) are what the
  # detections query.
  accessLogFormat = ''
    output stdout
    format filter {
      wrap json
      request>uri query {
        delete code
        delete token
      }
    }
  '';

  # One subdomain virtual host terminating TLS with the wildcard certificate
  # from security.acme. Caddy listens on the hostname and redirects plain
  # HTTP itself, which .dev requires because the whole TLD is HSTS-preloaded.
  mkHost = upstreamPort: {
    useACMEHost = cfg.publicDomain;
    logFormat = accessLogFormat;
    extraConfig = ''
      header Strict-Transport-Security "max-age=15552000; includeSubDomains"
      reverse_proxy http://127.0.0.1:${toString upstreamPort}
    '';
  };

  # Homepage's background image, shipped for the browser to fetch. Homepage's
  # config directory is a read-only store path and its public directory
  # belongs to the package, so the dashboard cannot serve the file itself. The
  # file follows homepage.backgroundWallpaper but takes the crisp variant:
  # the *_blurred files carry the soft frame the niri overview needs, which the
  # dashboard background must not show.
  homepageWallpaperFile =
    inputs.self.lib.wallpapers.available.${hl.homepage.backgroundWallpaper};
  homepageWallpaper = pkgs.runCommand "homepage-wallpaper" {} ''
    install -Dm444 ${../../home/wallpapers}/${homepageWallpaperFile} $out/${homepageWallpaperFile}
  '';

  # Static route for that image. The longer /bg match wins over the
  # catch-all below, so the route order in extraConfig does not matter.
  wallpaperRoute = ''
    handle_path /bg* {
      root * ${homepageWallpaper}
      file_server
    }
  '';

  # Dynamic route for the rotation-published image. The exact path handler is
  # declared before the static /bg* handler; Caddy's handle blocks are
  # mutually exclusive, so current.jpg is served from the live directory
  # instead of the store copy. no-store makes the browser refetch on reload
  # rather than reuse the previous wallpaper.
  dynamicWallpaperRoute = ''
    handle /bg/current.jpg {
      root * ${hl.homepage.backgroundWallpaperDir}
      rewrite * /current.jpg
      header Cache-Control "no-store"
      file_server
    }
  '';

  # Static route for the RustiCal calendar export consumed by Homepage's
  # calendar widget (the ical integration cannot send Basic auth, so
  # homepage.nix's timer writes the export to /run/rustical-export). Served
  # only on the dashboard origin, which is already tailnet-only.
  calendarExportRoute = ''
    handle /calendar.ics {
      root * /run/rustical-export
      file_server
    }
  '';

  # Homepage emits root-absolute /_next and /api URLs, so it needs the origin
  # root: at home.<publicDomain> its own hostname provides exactly that, and
  # the wallpaper handlers share the same origin with the dashboard.
  homepageConfig =
    ''
      header Strict-Transport-Security "max-age=15552000; includeSubDomains"
    ''
    + lib.optionalString (hl.homepage.backgroundWallpaperDir != null) dynamicWallpaperRoute
    + wallpaperRoute
    + lib.optionalString hl.rustical.enable calendarExportRoute
    + ''
      handle {
        reverse_proxy http://127.0.0.1:${toString hl.homepage.port}
      }
    '';

  # What the proxy can expose, one entry per service. The per-service options,
  # the assertions, the public virtual hosts and the MagicDNS path routes are
  # all generated from this table, so exposing a service is one entry here
  # instead of four matching blocks below.
  #
  #   port  loopback upstream
  #   path  prefix in the MagicDNS layout; null = no MagicDNS path route
  #         (Immich owns the root catch-all; host-only services are
  #         public-host only)
  #   host  subdomain in the publicDomain layout; null = not public
  #   mode  how the prefix reaches the upstream:
  #           keep         prefix kept (the app mounts its own base URL)
  #           strip        prefix stripped by handle_path
  #           script-name  prefix stripped, forwarded as X-Script-Name
  #           root         catch-all reverse_proxy (Immich only)
  #           host-only    public vhost only, requires path = null (RustiCal,
  #                        dufs and the read-only archive endpoint)
  serviceDefs = {
    immich = {
      enable = hl.immich.enable;
      port = hl.immich.port;
      path = null;
      host = "photos";
      mode = "root";
      description = "photos.<publicDomain>, or the root of the tailnet hostname";
    };
    navidrome = {
      enable = hl.navidrome.enable;
      port = hl.navidrome.port;
      path = "navidrome";
      host = "music";
      mode = "keep";
      description = "<tailnetDomain>/navidrome, or music.<publicDomain>";
    };
    grafana = {
      enable = hl.monitoring.enable;
      port = hl.monitoring.grafanaPort;
      path = "grafana";
      host = "grafana";
      mode = "keep";
      description = "<tailnetDomain>/grafana, or grafana.<publicDomain>";
    };
    adguard = {
      enable = hl.adguardhome.enable;
      port = hl.adguardhome.port;
      path = "adguard";
      host = "adguard";
      mode = "strip";
      description = "<tailnetDomain>/adguard, or adguard.<publicDomain>";
    };
    nextcloud = {
      enable = hl.nextcloud.enable;
      port = hl.nextcloud.port;
      path = "nextcloud";
      host = "cloud";
      mode = "strip";
      description = "<tailnetDomain>/nextcloud, or cloud.<publicDomain>";
    };
    rustical = {
      enable = hl.rustical.enable;
      port = hl.rustical.port;
      # Root-absolute CalDAV/frontend URLs and redirects: no subpath can work,
      # so only the public host vhost is generated (see the assertion below).
      path = null;
      host = "dav";
      mode = "host-only";
      description = "dav.<publicDomain> only (root-absolute paths; no MagicDNS path route)";
    };
    dufs = {
      enable = hl.dufs.enable;
      port = hl.dufs.port;
      # Root-absolute WebDAV paths and browser assets; a path prefix would
      # strip the prefix from DAV hrefs, so only the public host vhost is
      # generated (see the host-only assertion below).
      path = null;
      host = "files";
      mode = "host-only";
      description = "files.<publicDomain> only (root-absolute WebDAV paths; no MagicDNS path route)";
    };
    archive = {
      enable = hl.archive.enable;
      port = hl.archive.port;
      # Read-only dufs endpoint for the cold archive; same root-absolute
      # layout as dufs, so public host vhost only.
      path = null;
      host = "archive";
      mode = "host-only";
      description = "archive.<publicDomain> only (read-only dufs archive endpoint; no MagicDNS path route)";
    };
    seedvault = {
      enable = hl.dufs.seedvault.enable;
      port = hl.dufs.seedvault.port;
      # Writable dufs endpoint for GrapheneOS Seedvault phone backups; same
      # root-absolute WebDAV layout as dufs, so public host vhost only.
      path = null;
      host = "seedvault";
      mode = "host-only";
      description = "seedvault.<publicDomain> only (writable dufs Seedvault endpoint; no MagicDNS path route)";
    };
    calibreWeb = {
      enable = hl.calibreWeb.enable;
      port = hl.calibreWeb.port;
      path = "books";
      host = "books";
      mode = "script-name";
      description = "<tailnetDomain>/books, or books.<publicDomain>";
    };
  };

  route = s:
    if s.mode == "keep"
    then mkKeepRoute s.path s.port
    else if s.mode == "script-name"
    then mkScriptNameRoute s.path s.port
    else mkRoute s.path s.port;
in {
  options.modules.system.homelab.caddyProxy =
    {
      enable = lib.mkEnableOption "Caddy reverse proxy for Tailscale-accessible homelab services";

      tailnetDomain = lib.mkOption {
        type = lib.types.str;
        example = "m920q.tailf2f0ca.ts.net";
        description = "MagicDNS hostname for this node (host.tailnet.ts.net). Tailscale issues the TLS certificate for it, and the path-routed service layout lives here when publicDomain is null.";
      };

      publicDomain = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        example = "schausberger.dev";
        description = ''
          Apex domain under which each service is served as its own hostname
          (photos.<domain>, cloud.<domain>, ...). The wildcard certificate is
          issued with an ACME DNS-01 challenge at Cloudflare, so the zone's
          nameservers must be Cloudflare's and the sops secret
          acme/cloudflare-dns-token must hold a token with DNS edit permission
          for the zone. When null, services stay on path routes under
          tailnetDomain and no public certificate is requested.
        '';
      };

      acmeEmail = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Contact address for the ACME account. Required when publicDomain is set so expiry warnings reach a human.";
      };

      acmeEnvironmentFile = lib.mkOption {
        type = lib.types.nullOr lib.types.path;
        default = null;
        description = ''
          Environment file for lego holding CLOUDFLARE_DNS_API_TOKEN, the
          credential for the DNS-01 challenge. The host owns the file (sops
          template), so the module works on hosts without the sops module too.
          Required when publicDomain is set.
        '';
      };

      # Per-service toggles default to true when the corresponding service is
      # enabled, so enabling caddyProxy on a host automatically exposes all
      # active services without manual opt-in per service.
    }
    // lib.mapAttrs' (name: s:
      lib.nameValuePair name (lib.mkOption {
        type = lib.types.bool;
        default = s.enable;
        defaultText = lib.literalMD "modules.system.homelab.${name}.enable";
        description = "Expose ${name} through the proxy: ${s.description}.";
      }))
    serviceDefs;

  config = lib.mkIf cfg.enable {
    assertions =
      [
        {
          assertion = cfg.tailnetDomain != "";
          message = "modules.system.homelab.caddyProxy.tailnetDomain must be set (e.g. 'm920q.tailf2f0ca.ts.net')";
        }
      ]
      # A generated option defaults to its service enable, so this only fires
      # when a host overrides the toggle without enabling the service.
      ++ lib.mapAttrsToList (name: s: {
        assertion = !cfg.${name} || s.enable;
        message = "caddyProxy.${name} requires modules.system.homelab.${name}.enable = true";
      })
      serviceDefs
      ++ lib.mapAttrsToList (name: _: {
        # Host-only services (RustiCal, dufs, the Seedvault dufs endpoint and
        # the read-only archive endpoint) serve root-absolute paths, so the
        # MagicDNS path layout would generate a broken subpath route.
        assertion = !cfg.${name} || public;
        message = "caddyProxy.${name} requires caddyProxy.publicDomain: host-only services serve root-absolute paths and cannot run under a MagicDNS subpath";
      }) (lib.filterAttrs (_: s: s.mode == "host-only") serviceDefs)
      ++ lib.optionals public [
        {
          assertion = cfg.acmeEmail != null;
          message = "caddyProxy.acmeEmail must be set when publicDomain is used, so certificate expiry warnings reach a human";
        }
        {
          assertion = cfg.acmeEnvironmentFile != null;
          message = "caddyProxy.acmeEnvironmentFile must point at a root-readable file holding CLOUDFLARE_DNS_API_TOKEN when publicDomain is used";
        }
      ];

    # Allow Caddy to fetch TLS certificates from the local Tailscale daemon.
    # Without this, tailscaled rejects cert requests from the caddy user.
    services.tailscale.permitCertUid = "caddy";

    # The Cloudflare API token for the DNS-01 challenge is supplied by the
    # host as an environment file; the module never reads sops directly so it
    # can be evaluated on hosts without the sops module (VM tests included).
    security.acme.acceptTerms = lib.mkIf public true;
    security.acme.certs.${cfg.publicDomain} = lib.mkIf public {
      domain = cfg.publicDomain;
      extraDomainNames = ["*.${cfg.publicDomain}"];
      dnsProvider = "cloudflare";
      environmentFile = cfg.acmeEnvironmentFile;
      group = "caddy";
      email = cfg.acmeEmail;
    };

    services.caddy = {
      enable = true;
      # All certificates come from security.acme (public hostnames) or the
      # Tailscale daemon (MagicDNS hostname); disable Caddy's own ACME
      # resolver to avoid unnecessary outbound traffic.
      acmeCA = null;

      virtualHosts =
        if public
        then
          lib.optionalAttrs hl.homepage.enable {
            "home.${cfg.publicDomain}" = {
              useACMEHost = cfg.publicDomain;
              logFormat = accessLogFormat;
              extraConfig = homepageConfig;
            };
          }
          // lib.mapAttrs' (_name: s:
            lib.nameValuePair "${s.host}.${cfg.publicDomain}" (mkHost s.port))
          (lib.filterAttrs (_: s: s.host != null) publicServices)
        else {
          ${cfg.tailnetDomain} = {
            logFormat = accessLogFormat;
            extraConfig =
              ''
                tls {
                  get_certificate tailscale
                }
                # Caddy is the TLS endpoint; the upstream only sees plain HTTP,
                # so HSTS has to be set here. No preload: that is a
                # browser-distributed commitment this host cannot recall.
                header Strict-Transport-Security "max-age=15552000; includeSubDomains"
              ''
              + lib.concatStrings (lib.mapAttrsToList (_: s:
                  if s.path == null
                  then ""
                  else route s)
                publicServices)
              + lib.optionalString (hl.homepage.enable && hl.homepage.backgroundWallpaperDir != null) dynamicWallpaperRoute
              + lib.optionalString hl.homepage.enable wallpaperRoute
              + lib.optionalString (hl.homepage.enable && hl.rustical.enable) calendarExportRoute
              # .well-known redirects win over the Immich catch-all below: Caddy
              # routes to the handle whose path matcher is the longest match.
              + lib.optionalString cfg.nextcloud (mkWellKnownRedirects "/nextcloud")
              # Immich is served at root via a catch-all handle (lower priority than handle_path
              # blocks above). Tailscale only issues certs for the exact MagicDNS hostname, not
              # subdomains, so a dedicated virtualHost is not possible without external DNS.
              + lib.optionalString cfg.immich ''
                handle {
                  reverse_proxy http://127.0.0.1:${toString hl.immich.port}
                }
              '';
          };
        };
    };

    # Caddy state must survive reboots on an impermanence system.
    environment.persistence."/per".directories = [
      {
        directory = "/var/lib/caddy";
        user = "caddy";
        group = "caddy";
        mode = "0700";
      }
    ];
  };
}
