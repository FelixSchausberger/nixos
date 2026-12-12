{
  lib,
  stdenvNoCC,
  fetchurl,
}:
stdenvNoCC.mkDerivation (finalAttrs: {
  pname = "plannotator-tui";
  version = "0.21.1";

  # The musl release is a static PIE, so it runs on NixOS without patchelf.
  # The gnu asset needs a patched interpreter and adds nothing here.
  src = fetchurl {
    url = "https://github.com/plannotator/plannotator-tui/releases/download/v${finalAttrs.version}/plannotator-tui-x86_64-unknown-linux-musl";
    hash = "sha256-0K2GERYATu8kj28GTVU2IGXJ8mYvAZFKyo2iRkd1tDU=";
  };

  dontUnpack = true;
  installPhase = ''
    install -Dm755 $src $out/bin/plannotator-tui
  '';

  meta = {
    description = "Annotate Markdown and diffs in the terminal and send the review to an agent";
    homepage = "https://github.com/plannotator/plannotator-tui";
    license = lib.licenses.mit;
    mainProgram = "plannotator-tui";
    platforms = ["x86_64-linux"];
  };
})
