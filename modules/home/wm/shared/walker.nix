# Walker application launcher - shared configuration for the Niri session
{
  config,
  lib,
  pkgs,
  inputs,
  ...
}: let
  # Resolve terminal executable from the niri profile.
  terminalName = config.wm.niri.terminal;

  # Known terminals resolve to their store path; anything else falls back
  # to ghostty.
  terminalBins = {
    ghostty = "${pkgs.ghostty}/bin/ghostty";
    cosmic-term = "${pkgs.cosmic-term}/bin/cosmic-term";
    wezterm = "${pkgs.wezterm}/bin/wezterm";
  };

  terminalBin = terminalBins.${terminalName} or terminalBins.ghostty;

  # Walker serves the custom and wayle shells. Noctalia and dms ship
  # their own launchers, so walker stays disabled there to keep one
  # launcher owner.
  shellKeepsWalker =
    !(builtins.elem (config.wm.shell or "custom") ["noctalia" "dms"]);
in {
  imports = [
    inputs.walker.homeManagerModules.default
  ];

  config = lib.mkIf ((config.wm.niri.enable or false) && shellKeepsWalker) {
    programs.walker = {
      enable = true;
      runAsService = false;

      config = {
        # Search configuration
        search = {
          placeholder = "Search applications, files, and more...";
          delay = 0;
          hide_icons = false;
          force_keyboard_focus = true;
        };

        # UI configuration for lean appearance
        ui = {
          fullscreen = false;
          show_initial_entries = true;
          scroll_policy = "never";
          anchors = {
            left = false;
            right = false;
            top = true;
            bottom = false;
          };
          margins = {
            top = 10;
            bottom = 0;
            left = 0;
            right = 0;
            end = 0;
          };
        };

        # List configuration
        list = {
          height = 300;
          always_show = true;
          max_entries = 8;
        };

        # Module configuration
        modules = [
          {
            name = "applications";
            prefix = "";
            weight = 3;
          }
          {
            name = "runner";
            prefix = ">";
            weight = 2;
          }
          {
            name = "websearch";
            prefix = "?";
            weight = 1;
          }
          {
            name = "emoji";
            prefix = ":";
            weight = 1;
          }
          {
            name = "calc";
            prefix = "=";
            weight = 1;
          }
          {
            name = "clipboard";
            prefix = "v";
            weight = 1;
            max_entries = 10;
          }
        ];

        # Websearch engines
        websearch = {
          engines = {
            google = "https://www.google.com/search?q={}";
            ddg = "https://duckduckgo.com/?q={}";
            github = "https://github.com/search?q={}";
            nixpkgs = "https://search.nixos.org/packages?query={}";
            nix-options = "https://search.nixos.org/options?query={}";
          };
        };

        # Clipboard configuration
        clipboard = {
          max_entries = 200;
          image_height = 200;
        };

        # Applications configuration
        applications = {
          show_description = true;
          show_generic = false;
          use_generic = false;
          desktop_actions = false;
          context_aware_only = false;
        };

        # Runner configuration
        runner = {
          includes = [
            "/run/current-system/sw/bin"
            "${config.home.homeDirectory}/.nix-profile/bin"
            "/etc/profiles/per-user/${config.home.username}/bin"
          ];
          excludes = [];
        };

        terminal = terminalBin;
      };
    };

    # Required for clipboard module
    home.packages = with pkgs; [
      wl-clipboard
    ];
  };
}
