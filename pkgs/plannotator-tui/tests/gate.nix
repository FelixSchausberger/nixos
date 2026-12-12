{
  pkgs,
  plannotator-tui,
}:
pkgs.runCommand "plannotator-gate-test" {
  nativeBuildInputs = [
    pkgs.coreutils
    pkgs.python3
  ];
} ''
  export PLANNOTATOR_BIN="${plannotator-tui}/bin/plannotator-tui"
  python3 ${./gate.py}
  mkdir -p "$out"
''
