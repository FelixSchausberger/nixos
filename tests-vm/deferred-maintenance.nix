# NixOS VM Integration Test: Deferred Maintenance Window & Network Sanity Gate
#
# Validates that the maintenance module's nightly window correctly handles
# deferred networkd restarts with sanity-gate pre-checks and rollback, and that
# the next activation reclaims the rolled-back files instead of leaving them to
# shadow the generated network units.
_: {
  name = "deferred-maintenance";

  nodes.machine = {pkgs, ...}: {
    imports = [
      ../modules/system/maintenance.nix
      ../modules/system/security-hardening.nix
    ];

    config = {
      environment.systemPackages = [
        pkgs.iproute2
        pkgs.iputils
      ];

      networking.useNetworkd = true;
      networking.useDHCP = false;

      # VM tests drop switch-to-configuration unless the bootloader is
      # installed; the rollback check below needs a real activation to prove
      # the generated etc tree reclaims the copied network files.
      system.switch.enable = true;

      systemd.network = {
        enable = true;
        networks."10-eth1" = {
          matchConfig.Name = "eth1";
          networkConfig.DHCP = "no";
          address = ["192.168.1.2/24"];
          gateway = ["192.168.1.2"];
        };
      };

      modules.system.maintenance = {
        enable = true;
        deferredRestarts = {
          enable = true;
          services = ["systemd-networkd"];
          networkSanity = {
            interface = "eth1";
            address = "192.168.1.2/24";
            gateway = "192.168.1.2";
            networkFile = "/etc/systemd/network/10-eth1.network";
          };
        };
      };
    };
  };

  testScript = ''
    machine.wait_for_unit("multi-user.target")
    machine.wait_for_unit("systemd-networkd.service")

    # 1. Normal execution with healthy configuration
    machine.succeed("systemctl start network-maintenance.service")
    maint_log = machine.succeed("journalctl -u network-maintenance.service --grep='maintenance window finished' --quiet")
    assert "maintenance window finished" in maint_log, f"Maintenance did not complete cleanly: {maint_log}"

    # 1b. A second start must execute again: the oneshot has no
    #     RemainAfterExit, so it returns to inactive and every nightly timer
    #     fire starts fresh work instead of no-oping against active-exited.
    machine.succeed("systemctl start network-maintenance.service")
    runs = int(
        machine.succeed(
            "journalctl -u network-maintenance.service --grep='maintenance window finished' --quiet | wc -l"
        ).strip()
    )
    assert runs >= 2, f"Second maintenance start did not execute (found {runs} completions)"

    # 2. Verify the maintenance systemd timer exists
    machine.succeed("systemctl list-timers network-maintenance.timer --no-legend | grep -q network-maintenance")

    # 3. Corrupt network configuration file to trigger safety gate
    machine.succeed("rm -f /etc/systemd/network/10-eth1.network && echo '[Match]\nName=eth1' > /etc/systemd/network/10-eth1.network")

    # 4. Run maintenance again - should detect missing IP/gateway, abort the
    #    networkd restart safely, and fail the unit so `systemctl --failed`
    #    and the vitals score report it.
    machine.fail("systemctl restart network-maintenance.service")
    maint_log2 = machine.succeed(
        "journalctl -u network-maintenance.service --since='-5min' --quiet"
    )
    assert "missing static IP/gateway" in maint_log2 or "skipping networkd restart" in maint_log2, \
        f"Sanity gate failed to detect corruption: {maint_log2}"

    # 5. Verify networkd is still running (wasn't restarted with broken config)
    machine.succeed("systemctl is-active systemd-networkd.service")

    # 6. Verify the booted system still carries the original network config
    original_cfg = machine.succeed("cat /run/booted-system/etc/systemd/network/10-eth1.network")
    assert "Address=192.168.1.2/24" in original_cfg, f"Booted system config missing address: {original_cfg}"
    assert "Gateway=192.168.1.2" in original_cfg, f"Booted system config missing gateway: {original_cfg}"

    # 7. Rollback: keep the strings the pre-check looks for, but match an
    #    interface that does not exist. networkd restarts successfully and
    #    never applies the address, so the post-check times out and restores
    #    the booted generation's files.
    machine.succeed(
        "printf '[Match]\\nName=nonexistent\\n[Network]\\nAddress=192.168.1.2/24\\nGateway=192.168.1.2\\n' "
        "> /etc/systemd/network/10-eth1.network"
    )
    machine.fail("systemctl start network-maintenance.service")
    rolled_back = machine.succeed("readlink /etc/systemd/network/10-eth1.network").strip()
    assert rolled_back.startswith("/nix/store/"), f"rollback did not copy the booted unit: {rolled_back}"
    machine.succeed("ip addr show eth1 | grep -q 192.168.1.2")

    # 8. The rollback file is a store symlink, not a NixOS-managed one. Prove
    #    the next activation reclaims the same name instead of leaving the
    #    copied file active and shadowing the generated unit.
    machine.succeed("systemctl reset-failed network-maintenance.service")
    machine.succeed("/run/current-system/bin/switch-to-configuration test")
    reclaimed = machine.succeed("readlink /etc/systemd/network/10-eth1.network").strip()
    assert reclaimed.startswith("/etc/static/"), f"activation did not reclaim the network file: {reclaimed}"
    machine.succeed("systemctl restart systemd-networkd.service")
    machine.succeed("ip addr show eth1 | grep -q 192.168.1.2")
  '';
}
