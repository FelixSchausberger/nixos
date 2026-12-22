# NixOS VM Integration Test: a missing auxiliary pool is not a boot failure
#
# The auxiliary dataset is a noauto automount, so the ZFS module generates its
# import unit as a dependency of the mount unit instead of zfs-import.target.
# A pool that is absent at boot must therefore leave multi-user running; only
# an access to the mountpoint fails.
_: {
  name = "zfs-boot";

  nodes.machine = {pkgs, ...}: {
    boot.supportedFilesystems = ["zfs"];
    networking.hostId = "12345678";

    # No pool named "aux" exists: the import can never succeed during the test.
    # The VM module forces `fileSystems` to virtualisation.fileSystems, so the
    # entry has to be declared there to reach /etc/fstab.
    virtualisation.fileSystems."/per/mnt/aux" = {
      device = "aux/data";
      fsType = "zfs";
      neededForBoot = false;
      options = ["noauto" "x-systemd.automount" "zfsutil"];
    };

    environment.systemPackages = [pkgs.zfs];
  };

  testScript = ''
    machine.wait_for_unit("multi-user.target")

    # Boot is not emergency, and the auxiliary import was never pulled in.
    state = machine.succeed("systemctl is-system-running 2>/dev/null || true").strip()
    assert "maintenance" not in state, f"boot entered emergency mode: {state}"
    machine.succeed("systemctl is-active local-fs.target")
    machine.fail("systemctl is-active --quiet zfs-import-aux.service")

    requires = machine.succeed("systemctl show -p Requires --value zfs-import.target")
    assert "zfs-import-aux.service" not in requires, (
        f"zfs-import.target pulls the auxiliary import: {requires}"
    )

    # Trigger the lazy import through the mountpoint. It fails because the
    # pool is absent, but the failure must stay local to the mount.
    machine.fail("systemctl start per-mnt-aux.mount")
    machine.succeed("systemctl is-active multi-user.target")
    state = machine.succeed("systemctl is-system-running 2>/dev/null || true").strip()
    assert "maintenance" not in state, f"a failed auxiliary mount entered emergency mode: {state}"
  '';
}
