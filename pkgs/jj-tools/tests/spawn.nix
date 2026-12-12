{
  pkgs,
  jjseat,
}:
pkgs.runCommand "jjseat-spawn-test" {
  nativeBuildInputs = [
    pkgs.bash
    pkgs.coreutils
    pkgs.git
    pkgs.gnugrep
    pkgs.gnused
    pkgs.jq
    pkgs.jujutsu
    pkgs.sqlite
  ];
} ''
  export JJSEAT_TEST_BIN="${jjseat}/bin/jjseat"
  ${pkgs.bash}/bin/bash ${./spawn.sh}
  mkdir -p "$out"
''
