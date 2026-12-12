# One jj workspace per agent seat: create and claim at main@origin, title it
# once OpenCode names the session, and reclaim it only after the work is empty
# or absorbed and no live process or recent session holds it. The shell lives
# beside this file so the cleanup matrix exercises the shipped code.
{
  writeShellApplication,
  bash,
  coreutils,
  direnv,
  findutils,
  gh,
  gnugrep,
  gnused,
  jq,
  jujutsu,
  rip2,
  sqlite,
  util-linux,
}:
writeShellApplication {
  name = "jjseat";
  runtimeInputs = [
    bash
    coreutils
    direnv
    findutils
    gh
    gnugrep
    gnused
    jq
    jujutsu
    rip2
    sqlite
    util-linux
  ];
  text = builtins.readFile ./jjseat.sh;
}
