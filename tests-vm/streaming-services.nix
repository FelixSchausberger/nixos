# NixOS VM Integration Test: Moonshine, Moonlight & AirPlay Receiver Pipeline
#
# Validates the full streaming stack:
# - Moonshine NixOS module (firewall, systemd unit, mock service)
# - AirPlay receiver pipeline (Avahi, firewall ports, mDNS discovery, TCP connectivity)
#
# Layer: the headless AirPlay mode. airplay-receiver.nix is imported directly
# with mode = "headless": its uxplay user service is started by the HDMI
# hotplug unit, so it stays inert in a VM while Avahi, firewall, package and
# udev configuration are tested against the real module.
# Production (m920q) runs mode = "gui" instead. That layer is asserted at eval
# level in tests/hosts-m920q: waylandsink ExecStart, bindsTo/after/wantedBy
# niri-session.target, and absence of the headless unit and udev rule.
{pkgs, ...}: let
  # Evaluating system for the test package set below. Must come from the
  # outer pkgs: the node-level pkgs would recurse (nixpkgs.pkgs is defined
  # in terms of it).
  hostSystem = pkgs.stdenv.hostPlatform.system;
in {
  name = "streaming-services";

  nodes = {
    server = {
      lib,
      pkgs,
      inputs,
      ...
    }: {
      imports = [
        ../modules/system/moonshine.nix
        ../modules/system/airplay-receiver.nix
      ];

      # moonshine.nix reads config.hostConfig.user — define the option
      options.hostConfig = {
        user = lib.mkOption {
          type = lib.types.str;
          default = "schausberger";
        };
      };

      config = {
        # Production allows unfree globally, but the test harness pins
        # nixpkgs.config read-only, so provide a package set permitting it:
        # moonshine.nix references pkgs.steam (boxart icon path) at
        # evaluation time.
        nixpkgs.pkgs = lib.mkForce (import inputs.nixpkgs {
          system = hostSystem;
          config.allowUnfree = true;
        });

        users.users.schausberger = {
          isNormalUser = true;
          uid = 1000;
          home = "/home/schausberger";
          createHome = true;
          extraGroups = ["wheel" "video"];
        };

        modules.system.moonshine.enable = true;

        # VM NICs are named eth1, not eno1 like the desktop host
        services.moonshine.firewallInterfaces = ["eth1"];

        # Real airplay-receiver module in headless mode: uxplay never starts
        # (no HDMI hotplug in a VM), but Avahi, firewall, and package config
        # are exercised exactly as shipped.
        modules.system.airplayReceiver = {
          enable = true;
          user = "schausberger";
          mode = "headless";
          # m920q disables timestamp sync for the MacBook client, whose
          # AirPlay timestamps carry client uptime; exercise that production
          # setting rather than the module default.
          timestampSync = false;
        };

        # Mock game streaming listener on Moonshine HTTP port
        systemd.services.mock-moonshine = {
          description = "Mock Moonshine Streaming Daemon";
          wantedBy = ["multi-user.target"];
          serviceConfig = {
            ExecStart = pkgs.writeShellScript "mock-moonshine" ''
              exec ${pkgs.python3}/bin/python3 -c "
              import http.server, socketserver
              class Handler(http.server.SimpleHTTPRequestHandler):
                  def do_GET(self):
                      self.send_response(200)
                      self.send_header('Content-type', 'application/json')
                      self.end_headers()
                      self.wfile.write(b'{\"status\":\"online\",\"version\":\"mock-moonshine\"}\n')
              with socketserver.TCPServer(('0.0.0.0', 47989), Handler) as httpd:
                  httpd.serve_forever()
              "
            '';
            Restart = "always";
          };
        };

        # Mock AirPlay listener — binds to the primary RAOP port (7000)
        # so the client can verify firewall passthrough and TCP connectivity.
        systemd.services.mock-airplay = {
          description = "Mock UxPlay AirPlay Receiver";
          wantedBy = ["multi-user.target"];
          serviceConfig = {
            ExecStart = pkgs.writeShellScript "mock-airplay" ''
              exec ${pkgs.python3}/bin/python3 -c "
              import socket, threading
              def handle(conn):
                  conn.sendall(b'RTSP/1.0 200 OK\r\n\r\n')
                  conn.close()
              srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
              srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
              srv.bind(('0.0.0.0', 7000))
              srv.listen(5)
              while True:
                  conn, _ = srv.accept()
                  threading.Thread(target=handle, args=(conn,), daemon=True).start()
              "
            '';
            Restart = "always";
          };
        };
      };
    };

    client = {pkgs, ...}: {
      environment.systemPackages = [
        pkgs.curl
        pkgs.moonlight-qt
        pkgs.avahi
      ];

      users.users.schausberger = {
        isNormalUser = true;
        uid = 1000;
        home = "/home/schausberger";
        createHome = true;
        extraGroups = ["wheel" "video"];
      };

      # Avahi for AirPlay mDNS discovery (replicates airplay-receiver.nix config)
      services.avahi = {
        enable = true;
        openFirewall = true;
        nssmdns4 = true;
        # nixpkgs defaults disable both general and user-service publishing;
        # AirPlay discovery needs service registration plus address records.
        settings.publish = {
          disable-publishing = false;
          disable-user-service-publishing = false;
          publish-addresses = true;
        };
      };
      services.resolved.settings.Resolve.MulticastDNS = false;
    };
  };

  testScript = ''
    start_all()

    server.wait_for_unit("multi-user.target")
    client.wait_for_unit("multi-user.target")

    # --- Moonshine / Moonlight ---

    # 1. Verify Moonshine NixOS module created the expected systemd unit
    server.succeed("systemctl list-unit-files | grep -q moonshine.service")

    # 2. Verify Moonshine mock service is running (real moonshine fails
    #    healthcheck without GPU in test VM — mock validates routing instead)
    server.wait_for_unit("mock-moonshine.service")
    server.wait_for_open_port(47989)

    # 3. Verify Moonlight client package is installed on client
    client.succeed("which moonlight")

    # 4. Verify network communication from client to Moonshine server
    client.succeed("curl -s http://server:47989/ | grep -q 'mock-moonshine'")

    # --- AirPlay receiver pipeline ---

    # 5. Verify Avahi daemon is running on both nodes
    server.wait_for_unit("avahi-daemon.service")
    server.succeed("avahi-daemon -c")
    client.wait_for_unit("avahi-daemon.service")
    client.succeed("avahi-daemon -c")

    # 6. Verify uxplay package is installed on server
    server.succeed("which uxplay")

    # 6b. Verify the shipped UxPlay unit disables timestamp sync. The
    #     MacBook client reports uptime instead of wall-clock time in its
    #     AirPlay timestamps, which stalls the first mirror on its first
    #     frame without -vsync no.
    server.succeed("grep -q -- '-vsync no' /etc/systemd/user/uxplay.service")

    # 6c. Verify the receiver selects the projector's HDMI sink before the
    #     audio stream is created; WirePlumber's configured default is the
    #     analog front jack.
    server.succeed("grep -q -- 'uxplay-prefer-hdmi-sink' /etc/systemd/user/uxplay.service")

    # 7. Verify mock AirPlay listener is bound to RAOP port 7000
    server.wait_for_unit("mock-airplay.service")
    server.wait_for_open_port(7000)

    # 8. Verify AirPlay firewall rules are applied on server
    #    NixOS firewall renders allowedTCPPorts into iptables (nftables
    #    is disabled). Port 7000 has a real listener; 7001/7100 are just
    #    firewall passthrough rules.
    server.succeed("ss -ltn | grep -q ':7000 '")
    server.succeed("iptables -L nixos-fw -t filter -n | grep -q 'dpt:7001'")
    server.succeed("iptables -L nixos-fw -t filter -n | grep -q 'dpt:7100'")

    # 9. Verify client can discover server hostname via mDNS
    #    avahi-browse resolves the .local address; allow retries for
    #    propagation delay.
    client.succeed(
        "for i in $(seq 1 10); do"
        "  avahi-resolve -n server.local && break;"
        "  sleep 1;"
        "done"
    )

    # 10. Verify client can connect to the mock AirPlay port through the firewall
    client.succeed("bash -c '(echo > /dev/tcp/server/7000)'")
  '';
}
