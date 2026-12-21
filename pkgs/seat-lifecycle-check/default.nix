# Deterministic check for the workmux/jj seat bookmark lifecycle: jj-tidy
# protection, jjpush seat bookmark/PR head metadata persistence, and the
# removal policy after squash merge and local bookmark cleanup.
{
  pkgs,
  wmseatPolicy,
  jjpush,
  jjTidy,
}:
pkgs.runCommand "workmux-seat-lifecycle-check" {
  nativeBuildInputs = [
    pkgs.bash
    pkgs.coreutils
    pkgs.git
    pkgs.gnugrep
    pkgs.gnused
    pkgs.jujutsu
  ];
} ''
  export HOME="$TMPDIR/home"
  mkdir -p "$HOME" "$TMPDIR/gh-state" "$TMPDIR/bin"
  export FAKE_GH_STATE="$TMPDIR/gh-state"
  export FAKE_GH_LOG="$TMPDIR/gh.log"
  : >"$FAKE_GH_LOG"
  export CHECK_BASH="${pkgs.bash}/bin/bash"
  export WMSEAT_POLICY="${wmseatPolicy}/bin/wmseat-policy"
  export JJPUSH="${jjpush}/bin/jjpush"
  export JJ_TIDY="${jjTidy}/bin/jj-tidy"
  ${pkgs.bash}/bin/bash ${./check.sh}
  touch $out
''
