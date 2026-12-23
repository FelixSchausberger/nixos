# Shared retention layers for the sanoid datasets. Hosts own the dataset names
# and their host-specific datasets; the numeric policy for the two shapes that
# both ZFS hosts use lives here so a fleet-wide change cannot leave one behind
# (the 2026-09-16 cut from monthly 12 to 3 applied to desktop and m920q).
{
  # Snapshot-rich source for the persistence dataset.
  sourcePer = {
    frequently = 8;
    hourly = 24;
    daily = 7;
    weekly = 2;
    monthly = 3;
    yearly = 0;
    recursive = true;
  };

  # Replica policy: monthlies are the long-term layer, the finer layers stay on
  # the source. Replica targets are prune-only (autosnap = false): both source
  # and target are configured in sanoid, and an autosnap_* snapshot created on
  # the target with the same name as the source snapshot but a different GUID
  # makes `zfs receive -F` fail with "destination already exists". syncoid
  # never deletes a target snapshot, so without a policy here each replica
  # keeps everything the source ever pruned.
  replicaMonthly = {
    hourly = 0;
    daily = 0;
    weekly = 0;
    monthly = 24;
    yearly = 0;
    autosnap = false;
    autoprune = true;
  };
}
