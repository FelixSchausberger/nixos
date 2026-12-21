{
  pkgs,
  worker,
  orchestrator,
  designAuditor,
  config,
}:
pkgs.runCommand "opencode-permissions-check" {
  nativeBuildInputs = [
    (pkgs.python3.withPackages (ps: [ps.pyyaml]))
  ];
} ''
  python3 ${./check.py} ${worker} ${orchestrator} ${designAuditor} ${config}
  mkdir -p "$out"
''
