# NixOS VM Integration Test: emergency access and multi-user recovery
#
# A service required by local-fs.target fails once, so the boot enters
# emergency mode through local-fs.target's OnFailure=emergency.target. The
# test proves that networkd and the SSH socket are usable there, that the
# out-of-band alert publishes the LAN address, and that recover-multi-user
# clears the failed state and reaches multi-user without rebooting.
{pkgs, ...}: let
  alertSink = pkgs.writeText "alert-sink.py" ''
    import http.server
    import socketserver


    class Handler(http.server.BaseHTTPRequestHandler):
        def do_POST(self):
            length = int(self.headers.get("Content-Length", "0"))
            with open("/tmp/alert-body", "wb") as f:
                f.write(self.rfile.read(length))
            self.send_response(200)
            self.end_headers()
            self.wfile.write(b"ok")

        def log_message(self, *_args):
            pass


    # Serve until the VM is torn down: the boot alert fires as soon as
    # network-online.target is reached, which can happen right after the sink
    # starts. A single handle_request() would exit on that boot alert and close
    # the port before the test observes it.
    with socketserver.TCPServer(("127.0.0.1", 18080), Handler) as server:
        server.serve_forever()
  '';

  # Fails the first boot, then succeeds: the retry inside recover-multi-user is
  # what turns the failed local-fs target into a reached one. The marker lives
  # on the root filesystem, which is mounted before local-fs.target.
  breakLocalFs = pkgs.writeShellScript "break-local-fs-once" ''
    if [ -e /break-local-fs-once ]; then
      exit 0
    fi
    ${pkgs.coreutils}/bin/touch /break-local-fs-once
    exit 1
  '';
in {
  name = "emergency-access";

  nodes.machine = {lib, ...}: {
    imports = [
      ../modules/system/emergency-shell.nix
    ];

    # The test enters emergency before multi-user; keep the driver's virtio
    # console shell in that transaction or the test loses its control channel.
    # The default dependencies would order it after sysinit.target, which itself
    # waits for local-fs.target, so it must be free to start in parallel with
    # the failing local-fs transaction.
    systemd.services.backdoor = {
      unitConfig.DefaultDependencies = "no";
      wantedBy = ["local-fs.target" "emergency.target" "rescue.target"];
    };

    system.emergency = {
      enable = true;
      deadmanAutoRecover = true;
      alertNtfyUrlFile = "/etc/emergency-ntfy-url";
    };

    environment.etc."emergency-ntfy-url".text = "http://127.0.0.1:18080/emergency";

    networking.hostName = "emergency-test";
    networking.useNetworkd = true;
    systemd.network.networks."10-eth0" = {
      matchConfig.Name = "eth0";
      networkConfig.Address = ["192.168.1.10/24"];
    };

    services.openssh = {
      enable = true;
      settings.PermitRootLogin = lib.mkForce "yes";
    };

    # Minimal stand-in for comin so the helper's runtime hold is observable.
    systemd.services.comin = {
      wantedBy = ["multi-user.target"];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = "${pkgs.coreutils}/bin/true";
      };
    };

    systemd.services.break-local-fs = {
      requiredBy = ["local-fs.target"];
      # Default dependencies would order the unit after sysinit.target, which
      # is too late for a local-fs requirement and makes systemd drop the edge.
      unitConfig.DefaultDependencies = "no";
      after = ["-.mount"];
      before = ["local-fs.target"];
      serviceConfig = {
        Type = "oneshot";
        ExecStart = breakLocalFs;
      };
    };

    systemd.services.alert-sink = {
      # A persistent listener, not a oneshot: the test synchronizes on the port
      # and restarts emergency-alert against the live server.
      serviceConfig = {
        Type = "simple";
        ExecStart = "${pkgs.python3}/bin/python3 ${alertSink}";
      };
    };

    environment.systemPackages = with pkgs; [curl iproute2 python3];
  };

  testScript = ''
    # The failing local-fs dependency drops the boot into emergency. The
    # backdoor shell is wanted by local-fs/emergency, so the driver stays
    # usable while the failed boot converges.
    machine.wait_for_unit("emergency.target")

    # The emergency target pulls these; they need a few seconds after the
    # target is reached (networkd waits for udev, sshd for host-key generation).
    machine.wait_for_unit("systemd-networkd")
    machine.wait_for_unit("sshd.service")
    machine.succeed("ip -4 -o addr show scope global | grep -q '192.168.1.10/24'")
    machine.succeed("ss -ltn | grep -q ':22'")
    deadman = machine.succeed("systemctl show -p ActiveState --value emergency-deadman").strip()
    assert deadman in ("active", "activating"), f"deadman is not counting down: {deadman}"

    # The alert can fire before the sink exists on the first emergency entry;
    # restart it once the persistent sink is listening and assert that publish.
    machine.succeed("systemctl start --no-block alert-sink.service")
    machine.wait_until_succeeds("ss -ltn | grep -q ':18080 '", timeout=30)
    # Drop any body the boot-time alert delivered, so the assertions below
    # prove the restarted publish.
    machine.succeed("rm -f /tmp/alert-body")
    machine.succeed("systemctl restart emergency-alert.service")
    machine.wait_for_file("/tmp/alert-body")
    body = machine.succeed("cat /tmp/alert-body")
    assert "192.168.1.10" in body, f"alert body lacks the LAN address: {body}"
    assert "emergency-test reached" in body, f"alert body lacks the host state: {body}"

    machine.succeed("/run/current-system/sw/bin/recover-multi-user")

    machine.wait_for_unit("multi-user.target")
    machine.fail("systemctl is-active --quiet emergency-deadman")
    # The dummy comin is WantedBy multi-user; the runtime hold must keep it
    # inactive for the rest of the repair boot.
    machine.succeed("test -e /run/comin-hold")
    machine.succeed("test -e /run/systemd/system/comin.service.d/10-recover-hold.conf")
    machine.fail("systemctl is-active --quiet comin.service")
  '';
}
