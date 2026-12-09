{
  lib,
  stdenvNoCC,
  fetchFromGitHub,
}:
stdenvNoCC.mkDerivation {
  pname = "opencode-osc7577";
  version = "unstable-2026-11-26";

  # No release or tag exists; pin the only upstream commit. The plugin is
  # TypeScript loaded by OpenCode's Bun runtime, so there is nothing to build.
  src = fetchFromGitHub {
    owner = "oriori1703";
    repo = "opencode-osc7577";
    rev = "eb9d782983dce1c12092ad17e640bc05c6632b41";
    hash = "sha256-shWQIW0iR2uS2y9snyE+caCInc+mozo5ETsGwEUBSfs=";
  };

  dontBuild = true;

  postPatch = ''
    # OpenCode 2.5 removes OSC7577_TOKEN from process.env before TUI plugins
    # load and no longer runs the effect inside the slot claim the reporter
    # used, so the resume record went silent. Read the token from the OS
    # environment and poll the router instead.
    patch -p1 < ${./tui-opencode-25.patch}

    # The fleet starts the V2 TUI as `opencode2`. Rex checks the reported
    # program against the running process, so report the command that is
    # actually running; `opencode` would be rejected as program_differs.
    substituteInPlace src/tui.ts \
      --replace-fail '"opencode", "--session", current' '"opencode2", "--session", current'
  '';

  installPhase = ''
    runHook preInstall
    mkdir -p $out/share/opencode-osc7577
    cp -r package.json src LICENSE $out/share/opencode-osc7577/
    runHook postInstall
  '';

  meta = {
    description = "OpenCode plugin that reports its session over the Program Resume Protocol (OSC 7577)";
    homepage = "https://github.com/oriori1703/opencode-osc7577";
    license = lib.licenses.mit;
    platforms = lib.platforms.unix;
  };
}
