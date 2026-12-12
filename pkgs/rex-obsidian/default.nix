{
  lib,
  stdenvNoCC,
  fetchFromGitHub,
}:
stdenvNoCC.mkDerivation {
  pname = "rex-obsidian";
  version = "0.1.7";

  # The plugin is a Lua module loaded by init.lua; there is nothing to build.
  src = fetchFromGitHub {
    owner = "sudovinh";
    repo = "rex-obsidian";
    rev = "v0.1.7";
    hash = "sha256-IYqphQgeJFbRJ/SrmD1fpbg12ubYIyEyd3Ap/C6KVPc=";
  };

  dontBuild = true;

  installPhase = ''
    runHook preInstall
    mkdir -p $out/share/rex-obsidian
    cp -r lua init.lua skills LICENSE $out/share/rex-obsidian/
    runHook postInstall
  '';

  meta = with lib; {
    description = "Obsidian notes from the Rex command palette";
    homepage = "https://github.com/sudovinh/rex-obsidian";
    license = licenses.mit;
    platforms = platforms.unix;
  };
}
