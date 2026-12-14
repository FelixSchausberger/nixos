{pkgs}:
pkgs.runCommand "tuicr-review-test" {
  nativeBuildInputs = [
    pkgs.coreutils
    pkgs.git
    pkgs.python3
  ];
} ''
  export TUISR_BIN="${pkgs.tuicr}/bin/tuicr"
  python3 ${./review.py}
  mkdir -p "$out"
''
