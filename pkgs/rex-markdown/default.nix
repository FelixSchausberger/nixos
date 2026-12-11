{
  lib,
  stdenvNoCC,
  fetchFromGitHub,
}:
stdenvNoCC.mkDerivation {
  pname = "rex-markdown";
  version = "0.2.0";

  # The plugin is a Lua module loaded by init.lua; there is nothing to build.
  src = fetchFromGitHub {
    owner = "andrew-bierman";
    repo = "rex-markdown";
    rev = "v0.2.0";
    hash = "sha256-B0TPI/borlPGaSO9+SLp/eeFXqx/ydn4OHDpgIdrE6g=";
  };

  dontBuild = true;

  installPhase = ''
    runHook preInstall
    mkdir -p $out/share/rex-markdown
    cp -r lua LICENSE $out/share/rex-markdown/
    runHook postInstall
  '';

  meta = with lib; {
    description = "View Markdown inside Rex panes with renderer fallbacks and live reload";
    homepage = "https://github.com/andrew-bierman/rex-markdown";
    license = licenses.gpl3Only;
    platforms = platforms.unix;
  };
}
