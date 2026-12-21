# Deterministic policy matrix for wmseat-policy pre-remove.
{
  pkgs,
  wmseatPolicy,
}:
pkgs.runCommand "wmseat-policy-check" {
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
  mkdir -p "$HOME" "$TMPDIR/gh-state"
  export FAKE_GH_STATE="$TMPDIR/gh-state"
  export FAKE_GH_LOG="$TMPDIR/gh.log"
  : >"$FAKE_GH_LOG"
  export WMSEAT_POLICY="${wmseatPolicy}/bin/wmseat-policy"
  ${pkgs.bash}/bin/bash ${./check.sh}
  touch $out
''
