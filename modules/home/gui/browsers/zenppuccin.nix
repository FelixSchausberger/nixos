# Zenppuccin theme for the default Zen profile: theme prefs and the real-file
# seed. The theme sheets must be real copies rather than Home Manager store
# symlinks because about: pages run sandboxed and cannot follow symlinks out of
# the profile; userChrome.css carries the profile's hide-new-tab rule after the
# theme import.
{
  inputs,
  lib,
  pkgs,
  ...
}: let
  zenppuccin = import ../../../../lib/zenppuccin.nix;

  profilePath = ".config/zen/default";

  userChromeCss = pkgs.writeText "zen-default-userChrome.css" ''
    ${zenppuccin.imports.userChrome}

    /* Hide new tab button in vertical sidebar */
    #new-tab-button,
    #tabs-newtab-button,
    .zen-sidebar-action-button[data-action="new-tab"] {
      display: none !important;
    }
  '';

  userContentCss = pkgs.writeText "zen-default-userContent.css" ''
    ${zenppuccin.imports.userContent}
  '';

  seed = pkgs.callPackage ./zenppuccin-seed.nix {
    profile = profilePath;
    theme = inputs.zenppuccin;
    inherit (zenppuccin) cssFiles;
    userChrome = userChromeCss;
    userContent = userContentCss;
  };
in {
  programs.zen-browser.profiles.default.settings = zenppuccin.prefs;

  home.activation.zenppuccin-default = lib.hm.dag.entryAfter ["writeBoundary"] ''
    ${lib.getExe seed}
  '';
}
