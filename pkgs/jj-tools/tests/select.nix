{
  pkgs,
  jjseat,
}:
pkgs.runCommand "jjseat-select-test" {
  nativeBuildInputs = [
    pkgs.bash
    pkgs.coreutils
    pkgs.gnugrep
    pkgs.git
    pkgs.jq
    pkgs.jujutsu
  ];
} ''
  export JJSEAT_TEST_BIN="${jjseat}/bin/jjseat"
  ${pkgs.bash}/bin/bash ${./select.sh}
  mkdir -p "$out"
''
