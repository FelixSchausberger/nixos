# Shared reboot-pending predicate for the nightly health check and the
# interactive validate-system CLI.
#
# A deployed kernel is inert until reboot, and boot.kernelParams changes ride
# the kernel-params file while leaving the kernel store path untouched. The
# file is a whitespace-separated cmdline fragment, compared word-deduplicated
# because module param assignment is last-wins: reordering alone changes
# nothing, but any added, removed or changed word counts (observed 2026-10: a
# ZFS ARC cap change sat deployed and inactive on m920q for weeks with the
# same kernel binary and no alert).
#
# Sets current_kernel and booted_kernel (empty when unreadable), plus
# kernel_dirty and params_dirty (1 when a reboot is pending for that reason).
{pkgs}: ''
  current_kernel=$(readlink -f /run/current-system/kernel 2>/dev/null || true)
  booted_kernel=$(readlink -f /run/booted-system/kernel 2>/dev/null || true)
  kernel_dirty=0
  params_dirty=0
  if [[ "$current_kernel" != "$booted_kernel" ]]; then
    kernel_dirty=1
  fi
  if [[ -f /run/current-system/kernel-params && -f /run/booted-system/kernel-params ]] \
    && ! ${pkgs.diffutils}/bin/cmp -s \
      <(${pkgs.gnugrep}/bin/grep -aoE '[^[:blank:][:cntrl:]]+' /run/current-system/kernel-params | ${pkgs.coreutils}/bin/sort -u) \
      <(${pkgs.gnugrep}/bin/grep -aoE '[^[:blank:][:cntrl:]]+' /run/booted-system/kernel-params | ${pkgs.coreutils}/bin/sort -u); then
    params_dirty=1
  fi
''
