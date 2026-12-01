# NixOS VM Integration Test: boot-fallback generation pruning
#
# Adds a numbered profile generation pointing at a fake proven-bad toplevel,
# writes an exhausted boot-count entry for it, and runs the cleanup. The bad
# generation and its entry file must disappear; the running generation stays.
_: {
  name = "boot-fallback";

  nodes.machine = {pkgs, ...}: {
    imports = [../modules/system/boot-fallback.nix];

    # No alert channel in the VM: the option default derives from the
    # maintenance module, which this test does not import.
    modules.system.bootFallback = {
      enable = true;
      ntfyUrl = "";
      # One good generation is enough, so the fake bad one is pruned instead of
      # being kept for manual review.
      minGoodGenerations = 1;
    };

    # The entry suffix the module looks for is +0-<tries>; pin it so the test
    # fixture does not depend on the option default.
    boot.loader.systemd-boot.bootCounting.tries = 3;

    environment.systemPackages = [pkgs.nix];
  };

  testScript = ''
    machine.wait_for_unit("multi-user.target")

    fake = "/nix/store/00000000000000000000000000000000-nixos-system-fake"
    current = machine.succeed("readlink -f /run/current-system").strip()

    # The VM's system profile is a plain symlink, not a numbered generation
    # list. Create the running generation's link first so it counts as good.
    machine.succeed("mkdir -p /boot/loader/entries")
    machine.succeed(f"test -e /nix/var/nix/profiles/system-1-link || ln -s {current} /nix/var/nix/profiles/system-1-link")
    machine.succeed(f"ln -sfn {fake} /nix/var/nix/profiles/system-2-link")

    machine.succeed(f"printf 'title fake\\ninit={fake}/init\\n' > /boot/loader/entries/nixos-fake+0-3.conf")

    # RemainAfterExit keeps the boot-time run active, so a restart is the way
    # to execute the cleanup again with the fixtures in place.
    machine.succeed("systemctl restart boot-fallback-cleanup")

    machine.fail("test -L /nix/var/nix/profiles/system-2-link")
    machine.fail("test -e /boot/loader/entries/nixos-fake+0-3.conf")
    machine.succeed("test -e /run/current-system")
  '';
}
