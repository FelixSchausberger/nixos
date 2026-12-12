{
  pkgs,
  jjseat,
}:
pkgs.runCommand "jjseat-safety-test" {
  nativeBuildInputs = [
    pkgs.bash
    pkgs.coreutils
    pkgs.findutils
    pkgs.git
    pkgs.gnugrep
    pkgs.gnused
    pkgs.jujutsu
    pkgs.sqlite
  ];
} ''
  export JJSEAT_TEST_BIN="${jjseat}/bin/jjseat"
  ${pkgs.bash}/bin/bash ${./safety.sh}
  mkdir -p "$out"
''
