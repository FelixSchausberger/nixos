# One derivation per jj workflow command, split out of the home-manager module
# that wires them to fish so each tool reads and is reviewed on its own.
# jjwork rebases onto main@origin; jjpush turns a described change into an
# auto-merge PR; jjtest points comin's per-host testing bookmark at a change;
# jjseat creates, titles and safely reclaims agent seats. All are
# shell-agnostic writeShellApplication wrappers so automation and non-fish
# shells behave the same.
{
  callPackage,
  jj-slug,
}: let
  jj-tidy = callPackage ./jj-tidy.nix {};
  jjseatBase = callPackage ./jjseat.nix {};
  jjseat = jjseatBase.overrideAttrs (old: {
    passthru =
      (old.passthru or {})
      // {
        tests.spawn = callPackage ./tests/spawn.nix {jjseat = jjseatBase;};
        tests.safety = callPackage ./tests/safety.nix {jjseat = jjseatBase;};
        tests.select = callPackage ./tests/select.nix {jjseat = jjseatBase;};
      };
  });
in {
  inherit jj-tidy;
  jjwork = callPackage ./jjwork.nix {inherit jj-tidy;};
  jjpush = callPackage ./jjpush.nix {inherit jj-slug;};
  jjtest = callPackage ./jjtest.nix {};
  inherit jjseat;
}
