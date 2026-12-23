# NixOS VM Integration Test: ZFS Sanoid Snapshots & Syncoid Backup Pipeline
_: {
  name = "zfs-backup";

  nodes.machine = {pkgs, ...}: {
    imports = [
      ../modules/system/backup.nix
    ];

    boot.supportedFilesystems = ["zfs"];
    networking.hostId = "12345678";

    environment.systemPackages = [
      pkgs.sanoid
      pkgs.zfs
    ];

    # Configure backup module for test datasets
    modules.system.homelab.backup = {
      enable = true;
      sanoidDatasets = {
        "dpool/data" = {
          hourly = 24;
          daily = 7;
          weekly = 4;
          monthly = 12;
          yearly = 1;
          recursive = false;
        };
        # Every syncoid target needs a policy; the module asserts it. Replica
        # targets are prune-only: sanoid must not create its own autosnap_*
        # snapshots there, or a same-named snapshot with a different GUID
        # blocks `zfs receive -F` ("destination already exists").
        "bpool/backup/data" = {
          hourly = 0;
          daily = 0;
          weekly = 0;
          monthly = 12;
          yearly = 0;
          autosnap = false;
          autoprune = true;
        };
      };
      syncoidCommands = {
        "dpool-to-bpool" = {
          source = "dpool/data";
          target = "bpool/backup/data";
        };
      };
    };
  };

  testScript = ''
    machine.wait_for_unit("multi-user.target")

    # 1. Verify backup module created the expected systemd services
    machine.succeed("systemctl list-unit-files | grep -q sanoid.service")
    machine.succeed("systemctl list-unit-files | grep -q syncoid-dpool-to-bpool.service")

    # 2. Create backing loop files for ZFS test pools
    machine.succeed("truncate -s 3G /var/dpool.raw && truncate -s 3G /var/bpool.raw")
    machine.succeed("zpool create dpool /var/dpool.raw")
    machine.succeed("zpool create bpool /var/bpool.raw")
    machine.succeed("zfs create dpool/data")
    machine.succeed("zfs create -p bpool/backup")

    # 3. Write initial data
    machine.succeed("echo 'homelab secret data' > /dpool/data/important.txt")

    # 4. Run Syncoid first: the full receive creates the target dataset. A
    # pre-created target that sanoid already snapshotted would reject the
    # stream as non-empty.
    machine.succeed("systemctl start --wait syncoid-dpool-to-bpool.service")

    # 5. Take Sanoid snapshots now that the target dataset exists; its policy
    # is part of the module config, and sanoid fails on a missing dataset.
    machine.succeed("sanoid --take-snapshots")
    snapshots = machine.succeed("zfs list -t snapshot")
    assert "dpool/data@autosnap" in snapshots, f"Expected snapshot not found: {snapshots}"

    # 6. Verify at least one sanoid snapshot exists on the source
    snap_count = machine.succeed("zfs list -t snapshot -o name | grep -c 'dpool/data@autosnap_'")
    assert int(snap_count) >= 1, f"Expected at least 1 snapshot, got {snap_count}"

    # Replica targets are prune-only: sanoid must not create its own autosnap_*
    # snapshots there, or a same-named snapshot with a different GUID blocks
    # `zfs receive -F` ("destination already exists").
    target_snaps = machine.succeed("zfs list -H -t snapshot -o name bpool/backup/data")
    assert "@autosnap_" not in target_snaps, f"Replica target created autosnap snapshots: {target_snaps}"

    # The target keeps its pruning policy alongside autosnap = false.
    sections = {}
    current = None
    for line in machine.succeed("cat /etc/sanoid/sanoid.conf").splitlines():
        line = line.strip()
        if not line:
            continue
        if line.startswith("[") and line.endswith("]"):
            current = line[1:-1]
            sections[current] = {}
        elif "=" in line and current is not None:
            key, value = line.split("=", 1)
            sections[current][key.strip()] = value.strip()
    target_conf = sections.get("bpool/backup/data", {})
    assert target_conf.get("autosnap") == "false", f"Target autosnap not disabled: {target_conf}"
    assert target_conf.get("autoprune") == "true", f"Target autoprune not retained: {target_conf}"
    assert target_conf.get("monthly") == "12", f"Target retention missing: {target_conf}"

    # 7. Replication still succeeds after source autosnap snapshots exist, and
    # new data arrives incrementally.
    machine.succeed("echo 'post-snapshot change' > /dpool/data/after_snapshot.txt")
    machine.succeed("systemctl start --wait syncoid-dpool-to-bpool.service")

    # Ensure dataset is mounted after replication
    machine.succeed("zfs mount -a")

    # 8. Verify replicated dataset exists and data is intact
    machine.succeed("test -f /bpool/backup/data/important.txt")
    content = machine.succeed("cat /bpool/backup/data/important.txt")
    assert "homelab secret data" in content, f"Replication content mismatch: {content}"
    machine.succeed("test -f /bpool/backup/data/after_snapshot.txt")
    new_content = machine.succeed("cat /bpool/backup/data/after_snapshot.txt")
    assert "post-snapshot change" in new_content, f"Second replication content mismatch: {new_content}"
  '';
}
