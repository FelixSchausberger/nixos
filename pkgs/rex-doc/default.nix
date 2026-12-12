{
  lib,
  buildGoModule,
  fetchFromGitHub,
  nix-update-script,
}:
buildGoModule rec {
  pname = "rex-doc";
  version = "0.4.5";

  # rdxt reads and edits Markdown in a Rex pane. The upstream setup command
  # writes into ~/.config/rex/init.lua and the agents' skill folders; the
  # module wires the same assets declaratively instead.
  src = fetchFromGitHub {
    owner = "travelingflwr";
    repo = "rex-doc";
    rev = "v${version}";
    hash = "sha256-i4DzPHaL3XVFd97NyMazK+Pbi58MWp5dr7P6DD18GYE=";
  };

  vendorHash = "sha256-03gJY80xhxeLMBZqx5wlxFsKtYP0Wf7LueZFkvrx8xo=";

  subPackages = ["cmd/rdxt"];

  # subPackages narrows the default test run to cmd/rdxt; the upstream tests
  # live beside the internal packages.
  checkPhase = ''
    runHook preCheck
    go test ./...
    runHook postCheck
  '';

  # The release builds stamp main.version; -trimpath and -s -w come from
  # buildGoModule and the fixup phase.
  ldflags = ["-X main.version=${version}"];

  postInstall = ''
    install -Dm644 internal/setup/assets/plugin.lua $out/share/rex-doc/plugin.lua
    install -Dm644 internal/setup/assets/skill.md $out/share/rex-doc/skills/rdxt/SKILL.md
  '';

  # Upstream publishes tagged releases; the update is a version-and-hash bump.
  passthru.updateScript = nix-update-script {extraArgs = ["--flake"];};

  meta = with lib; {
    description = "Read and write Markdown as real text in a Rex terminal";
    homepage = "https://github.com/travelingflwr/rex-doc";
    license = licenses.mit;
    maintainers = [];
    mainProgram = "rdxt";
    platforms = platforms.unix;
  };
}
