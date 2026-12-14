{
  pkgs,
  worker,
  orchestrator,
  config,
}:
pkgs.runCommand "opencode-permissions-check" {
  nativeBuildInputs = [
    (pkgs.python3.withPackages (ps: [ps.pyyaml]))
  ];
} ''
  python3 ${./check.py} ${worker} ${orchestrator} ${config}
  mkdir -p "$out"
''
