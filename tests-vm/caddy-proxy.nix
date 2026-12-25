# NixOS VM Integration Test: Caddy Reverse Proxy & Homelab Interconnect
#
# Validates that the Caddy reverse proxy module generates correct routing
# config for homelab services. Port values are sourced from the canonical
# lib/homelab-ports.nix to prevent drift — any port change in a homelab
# module must update that file, and the namaka homelab-port-sync test
# validates the match.
#
# Heavy homelab services (Immich, Nextcloud, Monitoring) are not imported
# because they require databases, external storage, etc. Their port values
# are referenced via the shared homelabPorts attrset.
#
# Layer: Caddy's routing, served over plain HTTP. Production puts the
# Tailscale HTTPS front in front of it (tailnetDomain); this VM forces an
# http:// URL because it cannot obtain a certificate, so the Tailscale Serve
# and TLS layer is not covered here.
{inputs, ...}: {
  name = "caddy-proxy";

  nodes.machine = {
    lib,
    pkgs,
    ...
  }: let
    # Port values from the canonical source: lib/homelab-ports.nix
    ports = inputs.self.lib.homelabPorts;

    mkMockServer = name: port: message:
      pkgs.writeShellScript "mock-${name}" ''
        exec ${pkgs.python3}/bin/python3 -c "
        import http.server, socketserver
        class Handler(http.server.SimpleHTTPRequestHandler):
            def do_GET(self):
                self.send_response(200)
                self.send_header('Content-type', 'text/plain')
                self.end_headers()
                self.wfile.write(b'${message}\n')
        with socketserver.TCPServer(('127.0.0.1', ${toString port}), Handler) as httpd:
            httpd.serve_forever()
        "
      '';

    # Echoes the X-Script-Name header back in the body: the script-name
    # route (Calibre-Web) must forward that header to the upstream, since
    # its ReverseProxyPrefixFix generates all URLs from it.
    mkCalibreMock = port:
      pkgs.writeShellScript "mock-calibre" ''
        exec ${pkgs.python3}/bin/python3 -c "
        import http.server, socketserver
        class Handler(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                body = ('script-name=%s' % self.headers.get('X-Script-Name')).encode()
                self.send_response(200)
                self.send_header('Content-Type', 'text/plain')
                self.send_header('Content-Length', str(len(body)))
                self.end_headers()
                self.wfile.write(body)
        with socketserver.TCPServer(('127.0.0.1', ${toString port}), Handler) as httpd:
            httpd.serve_forever()
        "
      '';

    # Behaves like a BaseURL-configured Navidrome: it only answers under the
    # /navidrome prefix and replies to anything else (notably its unprefixed
    # root, what a prefix-stripping route forwards) with the root-absolute
    # redirect a BaseURL-less server emits. The containment check below fails
    # if that redirect ever reaches a client that entered under /navidrome/.
    mkNavidromeMock = port:
      pkgs.writeShellScript "mock-navidrome" ''
        exec ${pkgs.python3}/bin/python3 -c "
        import http.server, socketserver
        class Handler(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                if self.path.startswith('/navidrome'):
                    body = b'Mock Navidrome Response\n'
                    self.send_response(200)
                    self.send_header('Content-type', 'text/plain')
                    self.send_header('Content-Length', str(len(body)))
                    self.end_headers()
                    self.wfile.write(body)
                else:
                    self.send_response(302)
                    self.send_header('Location', '/app/')
                    self.end_headers()
        with socketserver.TCPServer(('127.0.0.1', ${toString port}), Handler) as httpd:
            httpd.serve_forever()
        "
      '';
  in {
    imports = [
      ../modules/system/homelab/caddy-proxy.nix
    ];

    options = {
      # Impermanence not available in test VM; caddy-proxy declares persistence
      environment.persistence = lib.mkOption {
        type = lib.types.attrsOf lib.types.anything;
        default = {};
      };

      # Tailscale module not imported; caddy-proxy sets permitCertUid
      services.tailscale = {
        permitCertUid = lib.mkOption {
          type = lib.types.str;
          default = "";
        };
      };

      # Homelab service options referenced by caddy-proxy assertions.
      # These are the minimal stubs needed — real modules are not imported
      # because their configs require databases, external storage, etc.
      modules.system.homelab = {
        immich = {
          enable = lib.mkOption {
            type = lib.types.bool;
            default = true;
          };
          port = lib.mkOption {
            type = lib.types.port;
            default = ports.immich;
          };
        };
        navidrome = {
          enable = lib.mkOption {
            type = lib.types.bool;
            default = true;
          };
          port = lib.mkOption {
            type = lib.types.port;
            default = ports.navidrome;
          };
        };
        monitoring = {
          enable = lib.mkOption {
            type = lib.types.bool;
            default = true;
          };
          grafanaPort = lib.mkOption {
            type = lib.types.port;
            default = ports.grafana;
          };
        };
        adguardhome = {
          enable = lib.mkOption {
            type = lib.types.bool;
            default = true;
          };
          port = lib.mkOption {
            type = lib.types.port;
            default = ports.adguard;
          };
        };
        nextcloud = {
          enable = lib.mkOption {
            type = lib.types.bool;
            default = true;
          };
          port = lib.mkOption {
            type = lib.types.port;
            default = ports.nextcloud;
          };
        };
        rustical = {
          enable = lib.mkOption {
            type = lib.types.bool;
            default = true;
          };
          port = lib.mkOption {
            type = lib.types.port;
            default = ports.rustical;
          };
        };
        dufs = {
          enable = lib.mkOption {
            type = lib.types.bool;
            default = true;
          };
          port = lib.mkOption {
            type = lib.types.port;
            default = ports.dufs;
          };
          seedvault = {
            enable = lib.mkOption {
              type = lib.types.bool;
              default = true;
            };
            port = lib.mkOption {
              type = lib.types.port;
              default = ports.seedvault;
            };
          };
        };
        archive = {
          enable = lib.mkOption {
            type = lib.types.bool;
            default = true;
          };
          port = lib.mkOption {
            type = lib.types.port;
            default = ports.archive;
          };
        };
        calibreWeb = {
          enable = lib.mkOption {
            type = lib.types.bool;
            default = true;
          };
          port = lib.mkOption {
            type = lib.types.port;
            default = ports.calibreWeb;
          };
        };
        homepage = {
          enable = lib.mkOption {
            type = lib.types.bool;
            default = true;
          };
          backgroundWallpaper = lib.mkOption {
            type = lib.types.str;
            default = inputs.self.lib.wallpapers.default;
          };
          backgroundWallpaperDir = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default = null;
          };
        };
      };
    };

    config = {
      environment.systemPackages = [pkgs.curl];
      modules.system.homelab.homepage.backgroundWallpaperDir = "/var/lib/homepage-wallpaper";

      # Mock upstreams on real ports from homelab modules
      systemd.services.mock-navidrome = {
        description = "Mock Navidrome";
        wantedBy = ["multi-user.target"];
        serviceConfig = {
          ExecStart = mkNavidromeMock ports.navidrome;
          Restart = "always";
        };
      };

      systemd.services.mock-adguard = {
        description = "Mock AdGuard";
        wantedBy = ["multi-user.target"];
        serviceConfig = {
          ExecStart = mkMockServer "adguard" ports.adguard "Mock AdGuard Response";
          Restart = "always";
        };
      };

      systemd.services.mock-immich = {
        description = "Mock Immich";
        wantedBy = ["multi-user.target"];
        serviceConfig = {
          ExecStart = mkMockServer "immich" ports.immich "Mock Immich Response";
          Restart = "always";
        };
      };

      systemd.services.mock-calibre = {
        description = "Mock Calibre-Web";
        wantedBy = ["multi-user.target"];
        serviceConfig = {
          ExecStart = mkCalibreMock ports.calibreWeb;
          Restart = "always";
        };
      };

      modules.system.homelab.caddyProxy = {
        enable = true;
        # http:// prefix forces HTTP-only listener — required in test VMs
        # where Tailscale is not available for TLS certificate provisioning.
        tailnetDomain = "http://m920q.test.local";
        # RustiCal, dufs, the writable Seedvault endpoint and the read-only
        # archive endpoint serve root-absolute paths and are exposed only as
        # <host>.<publicDomain>; this VM exercises the MagicDNS path layout,
        # so the expose toggles stay off (the module asserts publicDomain when
        # enabled). tests/homelab-port-sync checks the public
        # files/archive/seedvault vhosts.
        rustical = false;
        dufs = false;
        seedvault = false;
        archive = false;
      };
    };
  };

  testScript = ''
    machine.wait_for_unit("multi-user.target")
    machine.wait_for_unit("mock-navidrome.service")
    machine.wait_for_unit("mock-adguard.service")
    machine.wait_for_unit("mock-immich.service")
    machine.wait_for_unit("mock-calibre.service")
    machine.wait_for_unit("caddy.service")

    # 1. Test Navidrome path routing
    machine.succeed("curl -s -H 'Host: m920q.test.local' http://127.0.0.1/navidrome/ | grep -q 'Mock Navidrome Response'")

    # 2. Redirect containment: following redirects from a prefixed path must
    # never leave that prefix. The mock answers its unprefixed root with the
    # root-absolute redirect a BaseURL-less Navidrome emits, so a route that
    # strips the prefix lands the client on /app/ outside /navidrome/.
    final = machine.succeed(
        "curl -sL -o /dev/null -w '%{url_effective}' -H 'Host: m920q.test.local' http://127.0.0.1/navidrome/"
    ).strip()
    assert final.endswith("/navidrome/"), f"redirect escaped the prefix: {final}"

    # 3. Test AdGuard path routing
    machine.succeed("curl -s -H 'Host: m920q.test.local' http://127.0.0.1/adguard/ | grep -q 'Mock AdGuard Response'")

    # 4. Test Immich catch-all route at root
    machine.succeed("curl -s -H 'Host: m920q.test.local' http://127.0.0.1/api/v1/ping | grep -q 'Mock Immich Response'")

    # 5. Test Nextcloud .well-known redirects
    res = machine.succeed("curl -s -I -H 'Host: m920q.test.local' http://127.0.0.1/.well-known/carddav")
    assert "/nextcloud/remote.php/dav" in res, f"Redirect failed: {res}"

    # 6. Test the Calibre-Web script-name route forwards X-Script-Name
    machine.succeed("curl -s -H 'Host: m920q.test.local' http://127.0.0.1/books/ | grep -q 'script-name=/books'")

    # 6b. RustiCal cannot run under a subpath (root-absolute CalDAV/frontend
    # URLs), so the MagicDNS layout exposes no /dav route; the request falls
    # through to the Immich catch-all instead of a broken proxy.
    machine.succeed("curl -s -H 'Host: m920q.test.local' http://127.0.0.1/dav/ | grep -q 'Mock Immich Response'")

    # 6c. dufs, its writable Seedvault endpoint and the read-only archive
    # endpoint are host-only for the same root-absolute-path reason: no
    # /files, /seedvault or /archive route in the MagicDNS layout, so all
    # three fall through to the Immich catch-all.
    machine.succeed("curl -s -H 'Host: m920q.test.local' http://127.0.0.1/files/ | grep -q 'Mock Immich Response'")
    machine.succeed("curl -s -H 'Host: m920q.test.local' http://127.0.0.1/seedvault/ | grep -q 'Mock Immich Response'")
    machine.succeed("curl -s -H 'Host: m920q.test.local' http://127.0.0.1/archive/ | grep -q 'Mock Immich Response'")

    # 7. Verify Caddy is serving on port 80
    machine.succeed("curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1/ | grep -q '200'")

    # 8. Test the Homepage wallpaper static route serves the real image
    machine.succeed("curl -s -o /tmp/wallpaper.jpg -H 'Host: m920q.test.local' http://127.0.0.1/bg/solar-system.jpg")
    magic = machine.succeed("od -An -tx1 -N3 /tmp/wallpaper.jpg | tr -d ' \\n'")
    assert magic == "ffd8ff", f"wallpaper route did not serve a JPEG: {magic!r}"

    # 9. Test the live route serves the rotation-published current.jpg
    machine.succeed("mkdir -p /var/lib/homepage-wallpaper")
    machine.succeed("cp /tmp/wallpaper.jpg /var/lib/homepage-wallpaper/current.jpg")
    machine.succeed("curl -s -o /tmp/current-wallpaper.jpg -H 'Host: m920q.test.local' http://127.0.0.1/bg/current.jpg")
    magic = machine.succeed("od -An -tx1 -N3 /tmp/current-wallpaper.jpg | tr -d ' \\n'")
    assert magic == "ffd8ff", f"live wallpaper route did not serve a JPEG: {magic!r}"

    # 9b. Test the Homepage calendar export route serves the timer-written ICS
    machine.succeed("mkdir -p /run/rustical-export")
    machine.succeed("printf 'BEGIN:VCALENDAR\\r\\nEND:VCALENDAR\\r\\n' > /run/rustical-export/calendar.ics")
    machine.succeed("curl -s -H 'Host: m920q.test.local' http://127.0.0.1/calendar.ics | grep -q 'BEGIN:VCALENDAR'")

    # 10. Access logs land in the journal as JSON. Caddy redacts credential
    # headers itself; the log filter must drop OAuth-style query keys before
    # the line reaches the journal, where Alloy picks it up.
    machine.succeed(
        "curl -s -o /dev/null -H 'Host: m920q.test.local' "
        "-H 'Cookie: session=vm-test-cookie' "
        "-H 'Authorization: Bearer vm-test-auth' "
        "'http://127.0.0.1/navidrome/?code=vm-test-code&token=vm-test-query&state=kept'"
    )
    machine.wait_until_succeeds(
        "journalctl -u caddy --no-pager | grep -q 'http.log.access.*navidrome.*state=kept'",
        timeout=30,
    )
    access_logs = machine.succeed("journalctl -u caddy --no-pager")
    assert '"logger":"http.log.access' in access_logs, "access log line missing its logger"
    for secret in ("vm-test-cookie", "vm-test-auth", "vm-test-code", "vm-test-query"):
        assert secret not in access_logs, f"access log leaked {secret}"
  '';
}
