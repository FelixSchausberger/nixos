{
  lib,
  stdenvNoCC,
  fetchurl,
  fetchFromGitHub,
}: let
  version = "0.1.34";

  # The release ships a static musl build per architecture; upstream publishes
  # the matching .sha256 beside each tarball. Both values are pinned so a
  # replaced release asset cannot change the binary under the same tag.
  releaseHashes = {
    x86_64-linux = "sha256-z58I78u3xWCzEDb8d/PSDu7cti/42eXTVj9hfqZIdnE=";
    aarch64-linux = "sha256-3jYCsh2DPvT5PIG+dwsm4g7EgKphK2L8YeaH+81L0Qo=";
  };
  releaseTargets = {
    x86_64-linux = "x86_64-unknown-linux-musl";
    aarch64-linux = "aarch64-unknown-linux-musl";
  };
  system = stdenvNoCC.hostPlatform.system;
  target =
    releaseTargets.${system}
    or (throw "rexume: no release target for ${system}");

  # The OpenCode plugin and the skill stub are not part of the release
  # tarball, so the same tag is fetched as source. Both sides stay on one
  # version: the daemon rewrites the plugin it embeds when they differ.
  source = fetchFromGitHub {
    owner = "Entwining";
    repo = "rexume";
    rev = "v${version}";
    hash = "sha256-+f503AWc0qdzg2lWq8GZ6BDDxph2Cz4QoGL5RdLxsrE=";
  };
in
  stdenvNoCC.mkDerivation {
    pname = "rexume";
    inherit version;

    src = fetchurl {
      url = "https://github.com/Entwining/rexume/releases/download/v${version}/rexume-${version}-${target}.tar.gz";
      hash = releaseHashes.${system};
    };

    dontConfigure = true;
    dontBuild = true;
    # The release binary is static-pie; nothing needs an interpreter patched.
    dontPatchELF = true;

    installPhase = ''
      runHook preInstall

      install -Dm755 bin/rexume $out/bin/rexume

      # Wrap the TUI plugin in the client-plugin layout the fleet's own plugins
      # use (a package.json with ./tui, ./server and ./rpc entries). It is
      # registered from cli.json, not dropped into auto-discovered plugins/,
      # because the shared OpenCode server loads that directory too and this
      # plugin belongs to the terminal client only.
      #
      # OpenCode 2.4 still does not provide solid-js to this generated local
      # package: the host resolves it for packages that declare the dependency
      # (the osc7577 plugin does), but the upstream rexume plugin imports it
      # without declaring it and fails to load. Keep the router poll.
      plugin=$out/share/rexume/opencode
      mkdir -p "$plugin/src"
      cp ${source}/src/runtime/opencode/plugin.ts "$plugin/src/index.ts"
      patch -p1 -d "$plugin" < ${./opencode-plugin-no-solid-js.patch}
      cat > "$plugin/tui.ts" <<'EOF'
      export { default } from "./src/index"
      EOF
      printf 'export {}\n' > "$plugin/server.ts"
      printf 'export {}\n' > "$plugin/rpc.ts"
      cat > "$plugin/package.json" <<EOF
      {
        "name": "opencode-rexume",
        "version": "${version}",
        "type": "module",
        "exports": {
          "./server": "./server.ts",
          "./tui": "./tui.ts",
          "./rpc": "./rpc.ts",
          ".": "./tui.ts"
        },
        "license": "MIT"
      }
      EOF

      install -Dm644 ${source}/skills/rexume/SKILL.md $out/share/rexume/skills/rexume/SKILL.md
      install -Dm644 ${source}/LICENSE $out/share/rexume/LICENSE

      runHook postInstall
    '';

    meta = with lib; {
      description = "Task orchestration for coding-agent panes in the Rex multiplexer";
      homepage = "https://github.com/Entwining/rexume";
      license = licenses.mit;
      sourceProvenance = [sourceTypes.binaryNativeCode];
      platforms = ["x86_64-linux" "aarch64-linux"];
      mainProgram = "rexume";
    };
  }
