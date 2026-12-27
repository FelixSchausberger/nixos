# Native OpenCode client (Rust TUI plus the bundled TypeScript server).
#
# The upstream flake publishes only the TypeScript `opencode` and the desktop
# app, and nixpkgs ships only the TypeScript opencode and lags the bundled
# server, so the supported release archive is the source: it carries the
# client and the `opencode` server it starts, and `opencode.version` beside
# them, which the client reads to skip probing the server for a version.
# Building the client from source would mean the Rust client plus OpenTUI's
# native library.
#
# The client resolves its server as a sibling of its own executable, so the
# archive layout is kept intact under `lib/opencode-native` and only the client
# is linked into `bin`.
{
  lib,
  stdenvNoCC,
  fetchurl,
  autoPatchelfHook,
  glibc,
  stdenv,
}:
stdenvNoCC.mkDerivation (finalAttrs: {
  pname = "opencode-native";
  version = "0.1.0-preview.10";

  src = fetchurl {
    url = "https://github.com/anomalyco/opencode/releases/download/cli-rs-v${finalAttrs.version}/opencode-native-${finalAttrs.version}-x86_64-unknown-linux-gnu.tar.gz";
    hash = "sha256-y8Gyhp0fmPuNt5ZEjXcbBYVtir3t7svFRe00PXwM8oQ=";
  };

  nativeBuildInputs = [autoPatchelfHook];

  # Both executables are dynamically linked against glibc alone; libm,
  # libpthread and libdl are stubs in glibc 2.44.
  buildInputs = [glibc stdenv.cc.cc.lib];

  # The server is a Bun single-file executable, and both binaries are already
  # optimized builds; stripping 400 MB of them buys nothing.
  dontStrip = true;
  dontConfigure = true;
  dontBuild = true;

  installPhase = ''
    runHook preInstall

    mkdir -p $out/lib/opencode-native $out/bin
    cp -r . $out/lib/opencode-native/
    ln -s ../lib/opencode-native/opencode-native $out/bin/opencode-native

    runHook postInstall
  '';

  meta = {
    description = "OpenCode native terminal client with its bundled server";
    homepage = "https://github.com/anomalyco/opencode";
    license = lib.licenses.mit;
    sourceProvenance = [lib.sourceTypes.binaryNativeCode];
    mainProgram = "opencode-native";
    platforms = ["x86_64-linux"];
  };
})
