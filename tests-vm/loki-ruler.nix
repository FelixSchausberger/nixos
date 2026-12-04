# NixOS VM Integration Test: Loki ruler alert path.
#
# Boots Loki with the production logging module, loads the Caddy access rules
# from the local ruler store, pushes one synthetic access line, and verifies
# the alert reaches an Alertmanager-shaped endpoint. This is the layer that
# catches what eval cannot see: the tenant directory the local store scans, an
# invalid LogQL expression, and a ruler that never calls Alertmanager.
#
# The mock replaces Alertmanager because only the ruler-to-alertmanager hop is
# under test here; monitoring-alerting.nix covers Alertmanager to ntfy.
{pkgs, ...}: {
  name = "loki-ruler";

  nodes.machine = {lib, ...}: let
    alertmanagerMock = pkgs.writeText "mock-alertmanager.py" ''
      import http.server


      class Handler(http.server.BaseHTTPRequestHandler):
          def do_POST(self):
              length = int(self.headers.get("Content-Length", 0))
              body = self.rfile.read(length)
              with open("/tmp/alertmanager-post.json", "ab") as f:
                  f.write(body + b"\n")
              self.send_response(200)
              self.end_headers()
              self.wfile.write(b"{}")

          def log_message(self, *args):
              pass


      http.server.HTTPServer(("127.0.0.1", 9093), Handler).serve_forever()
    '';
  in {
    imports = [
      ../modules/system/homelab/logging.nix
    ];

    options = {
      # Impermanence is absent in the test VM.
      environment.persistence = lib.mkOption {
        type = lib.types.attrsOf lib.types.anything;
        default = {};
      };

      # The logging module gates the ruler on both ends of the pipeline; these
      # stubs stand in for the modules that own them in production.
      modules.system.homelab = {
        caddyProxy.enable = lib.mkOption {
          type = lib.types.bool;
          default = false;
        };
        monitoring = {
          enable = lib.mkOption {
            type = lib.types.bool;
            default = false;
          };
          alerting.enable = lib.mkOption {
            type = lib.types.bool;
            default = false;
          };
        };
      };
    };

    config = {
      modules.system.homelab.logging.enable = true;
      modules.system.homelab.caddyProxy.enable = true;
      modules.system.homelab.monitoring = {
        enable = true;
        alerting.enable = true;
      };

      systemd.services.mock-alertmanager = {
        wantedBy = ["multi-user.target"];
        serviceConfig = {
          ExecStart = "${pkgs.python3}/bin/python3 ${alertmanagerMock}";
          Restart = "always";
        };
      };
    };
  };

  testScript = ''
    import base64
    import json

    machine.wait_for_unit("loki.service")
    machine.wait_for_unit("mock-alertmanager.service")
    machine.wait_for_open_port(3100)
    machine.wait_for_open_port(9093)

    # The local ruler store scans <directory>/fake; a wrong tenant or a rule
    # file the parser rejects would leave this list empty.
    rules = machine.succeed("curl -sf http://127.0.0.1:3100/loki/api/v1/rules")
    assert "CaddySensitivePathProbe" in rules, rules
    assert "CaddyServerErrorBurst" in rules, rules
    assert "CaddyMalformedRequestBurst" in rules, rules

    # One scanner-shaped line proves the store, the parser and the notifier
    # together; the other two rules use the same path and expression syntax.
    timestamp = machine.succeed("date +%s%N").strip()
    line = json.dumps({
        "level": "info",
        "logger": "http.log.access.log0",
        "msg": "handled request",
        "request": {
            "remote_ip": "203.0.113.9",
            "method": "GET",
            "host": "probe.example",
            "uri": "/.env",
        },
        "status": 404,
    })
    payload = json.dumps({
        "streams": [{
            "stream": {"unit": "caddy.service", "host": "m920q"},
            "values": [[timestamp, line]],
        }]
    })
    encoded = base64.b64encode(payload.encode()).decode()
    machine.succeed(f"echo {encoded} | base64 -d > /tmp/loki-push.json")
    machine.succeed(
        "curl -sf -X POST -H 'Content-Type: application/json' "
        "--data @/tmp/loki-push.json http://127.0.0.1:3100/loki/api/v1/push"
    )
    machine.wait_until_succeeds(
        "grep -q CaddySensitivePathProbe /tmp/alertmanager-post.json", timeout=180
    )
    posted = machine.succeed("cat /tmp/alertmanager-post.json")
    assert '"alertname":"CaddySensitivePathProbe"' in posted, posted
    assert '"request_host":"probe.example"' in posted, posted
    assert '"request_remote_ip":"203.0.113.9"' in posted, posted
    assert '"priority":"default"' in posted, posted
  '';
}
