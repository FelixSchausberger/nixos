# NixOS VM Integration Test: AirPlay mirroring into UxPlay
#
# Layer: pair-setup, decrypt and the GStreamer media pipelines. UxPlay runs
# with fakesink sinks, so the test needs no DRM device, compositor or sound
# server; doubletake sends its synthetic video pattern and 440 Hz tone.
# Production's waylandsink/kmssink, HDMI sink selection and hotplug stay
# covered by streaming-services and the m920q eval assertions.
{
  pkgs,
  self,
  ...
}: let
  system = pkgs.stdenv.hostPlatform.system;
  doubletake = self.packages.${system}.doubletake;
in {
  name = "airplay-mirror";

  nodes = {
    receiver = {pkgs, ...}: {
      imports = [../modules/system/airplay-receiver.nix];

      users.users.schausberger = {
        isNormalUser = true;
        uid = 1000;
        home = "/home/schausberger";
        createHome = true;
        extraGroups = ["video"];
      };

      # The real module supplies Avahi, the firewall ports and the package.
      # Its headless user unit stays inert without an HDMI hotplug, so the
      # test starts a system instance on the same legacy ports instead.
      modules.system.airplayReceiver = {
        enable = true;
        user = "schausberger";
        mode = "headless";
        timestampSync = false;
      };

      systemd.services.uxplay-test = {
        wantedBy = ["multi-user.target"];
        after = ["avahi-daemon.service" "network.target"];
        serviceConfig = {
          User = "schausberger";
          Environment = "HOME=/home/schausberger";
          ExecStart = "${pkgs.coreutils}/bin/stdbuf -oL ${pkgs.uxplay}/bin/uxplay -n AirPlayTest -nh -vsync no -vs fakesink -as fakesink -p";
          Restart = "no";
        };
      };
    };

    sender = {
      environment.systemPackages = [doubletake];
      # The receiver sends its timing probes to an ephemeral UDP port on the
      # sender; the test network has no reason to filter it.
      networking.firewall.enable = false;
    };
  };

  testScript = ''
    start_all()

    receiver.wait_for_unit("multi-user.target")
    receiver.wait_for_unit("avahi-daemon.service")
    receiver.wait_for_unit("uxplay-test.service")
    receiver.wait_for_open_port(7000)

    sender.wait_for_unit("multi-user.target")
    sender.succeed("getent hosts receiver >/dev/null")

    # doubletake exits 124 when timeout stops the otherwise endless mirror.
    sender.succeed(
        "rc=0; timeout --signal=TERM --kill-after=5 25 doubletake"
        " -target receiver -test -hwaccel none -debug"
        " > /tmp/doubletake.log 2>&1 || rc=$?;"
        ' [ "$rc" -eq 0 ] || [ "$rc" -eq 124 ]'
    )

    sender.succeed("grep -q 'pairing complete' /tmp/doubletake.log")
    sender.succeed("grep -q 'mirror session ready' /tmp/doubletake.log")
    sender.succeed("grep -q 'audio capture started' /tmp/doubletake.log")
    sender.fail("grep -q 'mirror setup failed' /tmp/doubletake.log")

    receiver.succeed(
        "journalctl -u uxplay-test.service --no-pager"
        " | grep -q 'Client identified as User-Agent'"
    )
    receiver.succeed(
        "journalctl -u uxplay-test.service --no-pager"
        " | grep -q 'Begin streaming to GStreamer video pipeline'"
    )
    receiver.succeed(
        "journalctl -u uxplay-test.service --no-pager"
        " | grep -q 'start audio connection'"
    )
    receiver.fail(
        "journalctl -u uxplay-test.service --no-pager"
        " | grep -q 'decryption of video packet failed'"
    )
  '';
}
