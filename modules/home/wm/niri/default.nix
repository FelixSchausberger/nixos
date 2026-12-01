{
  lib,
  pkgs,
  config,
  inputs,
  ...
}: let
  cfg = config.wm.niri;
  # Stylix does not theme niri itself (there is no target); read its generated
  # palette here so the focus ring follows the selected scheme. Hosts without
  # Stylix (the headless desktop) keep the Catppuccin fallbacks.
  stylixColors =
    config.lib.stylix.colors.withHashtag or {
      base03 = "#45475a";
      base08 = "#f38ba8";
      base09 = "#fab387";
      base0B = "#a6e3a1";
      base0D = "#89b4fa";
      base0E = "#cba6f7";
    };

  # Package mappings for applications
  browserPkg =
    if cfg.browser == "zen"
    then inputs.zen-browser.packages.${pkgs.stdenv.hostPlatform.system}.default
    else if cfg.browser == "firefox"
    then pkgs.firefox
    else if cfg.browser == "chromium"
    then pkgs.chromium
    else pkgs.firefox;

  terminalPkg =
    if cfg.terminal == "ghostty"
    then pkgs.ghostty
    else if cfg.terminal == "cosmic-term"
    then pkgs.cosmic-term
    else if cfg.terminal == "wezterm"
    then pkgs.wezterm
    else pkgs.ghostty;

  # File manager lookup: package and desktop ID follow the fileManager
  # option so switching managers updates install, env, and MIME defaults
  # together. Unknown values fall back to COSMIC Files, matching the
  # silent-fallback style of terminalPkg/browserPkg above.
  fileManagerEntries = {
    cosmic-files = {
      package = pkgs.cosmic-files;
      desktopId = "com.system76.CosmicFiles.desktop";
    };
    nautilus = {
      package = pkgs.nautilus;
      desktopId = "org.gnome.Nautilus.desktop";
    };
  };

  fileManagerInfo =
    fileManagerEntries.${cfg.fileManager}
    or fileManagerEntries.cosmic-files;

  fileManagerPkg = fileManagerInfo.package;

  # Full-layer shells (noctalia, dms) replace the launcher (walker) and
  # the OSD (avizo) with their own. Wayle has no launcher, so walker
  # stays for custom and wayle.
  shellKeepsWalker =
    !(builtins.elem (config.wm.shell or "custom") ["noctalia" "dms"]);

  # The GNOME-style overview flow (Super opens the overview with the
  # walker search on top) belongs to the custom walker + ironbar stack.
  customShell = (config.wm.shell or "custom") == "custom";

  # Super alone toggles the overview: opens it with the walker search on
  # top; Super again (or Escape, or picking an app) closes everything.
  # niri release binds only fire when no other key was pressed, so
  # Super+D and friends never trigger the overview.
  overviewToggle = pkgs.writeShellScriptBin "niri-overview-toggle" ''
    set -eu
    niri=${config.programs.niri.package}/bin/niri
    if [ "$("$niri" msg --json overview-state | ${pkgs.jq}/bin/jq -r .is_open)" = "true" ]; then
      "$niri" msg action close-overview
    else
      "$niri" msg action open-overview
      ${inputs.walker.packages.${pkgs.stdenv.hostPlatform.system}.default}/bin/walker || true
      "$niri" msg action close-overview
    fi
  '';
in {
  imports = [
    ./keybinds.nix
    ../shared/ironbar.nix # Floating pill bar with dynamic workspaces and popup widgets
    # Desktop shell implementations parameterized by session target.
    # wm.shell selects which one activates; custom keeps the modules below.
    (import ../shared/wayle.nix "niri-session.target") # Rust/GTK4 shell: bar, notifications, OSD
    (import ../shared/noctalia.nix "niri-session.target") # Native C++ shell: full layer replacement
    (import ../shared/dms.nix "niri-session.target") # quickshell/Go shell: full layer replacement
    # Shared options and imports (imported once)
    ../shared-imports.nix # Shared homeManager module imports
    ../shared/satty.nix
    (import ../shared/stasis.nix "niri-session.target") # Wayland idle manager with media detection
    ../shared/awww-coordinated.nix # awww wallpaper daemon, enabled via wm.awww options below
    (import ../shared/wired.nix "niri-session.target") # Modern notification daemon configuration
    (import ../shared/waylock.nix "niri-session.target") # Screen locker
  ];

  options.wm.niri = {
    enable = lib.mkEnableOption "Niri window manager";

    windowRules = lib.mkOption {
      type = lib.types.listOf lib.types.attrs;
      default = [];
      description = "Additional window rules for Niri";
      example = [
        {
          matches = [{app-id = "^firefox$";}];
          open-on-workspace = "3";
        }
      ];
    };

    terminal = lib.mkOption {
      type = lib.types.str;
      default = "ghostty";
      description = "Default terminal emulator";
      example = "cosmic-term, ghostty, wezterm";
    };

    browser = lib.mkOption {
      type = lib.types.str;
      default = "zen";
      description = "Default browser";
      example = "zen, firefox, chromium";
    };

    fileManager = lib.mkOption {
      type = lib.types.str;
      default = "cosmic-files";
      description = "Default file manager (cosmic-files, nautilus)";
      example = "cosmic-files";
    };

    outputs = lib.mkOption {
      type = lib.types.listOf (
        lib.types.submodule {
          options = {
            name = lib.mkOption {
              type = lib.types.str;
              description = "Output name";
            };
            mode = lib.mkOption {
              type = lib.types.nullOr (
                lib.types.submodule {
                  options = {
                    width = lib.mkOption {
                      type = lib.types.int;
                      description = "Output width in pixels";
                    };
                    height = lib.mkOption {
                      type = lib.types.int;
                      description = "Output height in pixels";
                    };
                    refresh = lib.mkOption {
                      type = lib.types.nullOr lib.types.float;
                      description = "Refresh rate in Hz";
                      default = null;
                    };
                  };
                }
              );
              default = null;
            };
            enable = lib.mkOption {
              type = lib.types.bool;
              default = true;
              description = "Whether this output should be enabled";
            };
            scale = lib.mkOption {
              type = lib.types.nullOr lib.types.float;
              default = null;
              description = "Output scale factor";
            };
            transform = lib.mkOption {
              type = lib.types.nullOr (
                lib.types.submodule {
                  options = {
                    flipped = lib.mkOption {
                      type = lib.types.bool;
                      default = false;
                      description = "Whether to vertically flip output";
                    };
                    rotation = lib.mkOption {
                      type = lib.types.enum [
                        0
                        90
                        180
                        270
                      ];
                      default = 0;
                      description = "Counter-clockwise output rotation in degrees";
                    };
                  };
                }
              );
              default = null;
              description = "Output transform";
            };
            position = lib.mkOption {
              type = lib.types.nullOr (
                lib.types.submodule {
                  options = {
                    x = lib.mkOption {
                      type = lib.types.int;
                      description = "X position";
                    };
                    y = lib.mkOption {
                      type = lib.types.int;
                      description = "Y position";
                    };
                  };
                }
              );
              default = null;
            };
          };
        }
      );
      default = [];
      description = "Output configuration";
      example = [
        {
          name = "DP-1";
          mode = {
            width = 2560;
            height = 1440;
            refresh = 144.0;
          };
          scale = 1.0;
          position = {
            x = 0;
            y = 0;
          };
        }
      ];
    };

    scratchpad = {
      notesApp = lib.mkOption {
        type = lib.types.enum [
          "obsidian"
        ];
        default = "obsidian";
        description = "Notes application for scratchpad";
      };

      musicApp = lib.mkOption {
        type = lib.types.enum [
          "spotify"
          "spotify-player"
        ];
        default = "spotify";
        description = "Music application for scratchpad";
      };
    };
  };

  config = lib.mkIf cfg.enable {
    # Enable awww wallpaper daemon for all niri hosts by default
    wm.awww = {
      enable = lib.mkDefault true;
      sessionTarget = lib.mkDefault "niri-session.target";
    };

    # Enable which-key for keybind discovery
    wm.which-key.enable = true;

    home = {
      packages = with pkgs;
        [
          # Niri-specific utilities
          terminalPkg # Default terminal for this profile (e.g. ghostty)
          swappy # Screenshot annotation
          cliphist # Clipboard history
          udiskie # Auto-mount
          fileManagerPkg # File manager selected via wm.niri.fileManager
          # Cursor themes
          adwaita-icon-theme # For Adwaita cursor theme
          bibata-cursors # Better cursor theme
          gnome-themes-extra # Additional cursor themes
          hicolor-icon-theme # Base icon theme

          # Screenshot tools provided by shared/satty.nix
        ]
        ++ lib.optionals shellKeepsWalker [
          inputs.walker.packages.${pkgs.stdenv.hostPlatform.system}.default # Wayland-native application launcher with plugins
        ]
        ++ lib.optionals (!shellKeepsWalker) [
          avizo # OSD for volume/brightness (noctalia and dms render their own OSD)
        ]
        ++ lib.optionals (cfg.browser != "zen") [
          browserPkg # Zen is provided by programs.zen-browser
        ];

      # Home environment variables for proper cursor theme support
      sessionVariables = {
        XCURSOR_THEME = "Bibata-Modern-Classic";
        XCURSOR_SIZE = "24";
      };
    };

    # Ghostty command and shell integration live in
    # modules/home/gui/terminals/ghostty.nix (single source).
    # Ghostty background-blur stays unset: it is KDE/macOS-only,
    # transparency here lets the Niri compositor blur show through.

    # Directory MIME default follows the fileManager option. Without an
    # explicit default, codium.desktop wins mimeinfo.cache sort order and
    # captures xdg-open on directories (Steam "Browse Local Files" included).
    xdg.mimeApps.defaultApplications = {
      "inode/directory" = [fileManagerInfo.desktopId];
    };

    # Walker prefers DBus activation for Ghostty desktop entries, which can start
    # the daemon without opening a window. Override the desktop entry in
    # ~/.local/share/applications so launchers use direct Exec instead.
    xdg.desktopEntries."com.mitchellh.ghostty" = {
      name = "Ghostty";
      exec = "${pkgs.ghostty}/bin/ghostty --gtk-single-instance=true";
      terminal = false;
      type = "Application";
      categories = [
        "System"
        "TerminalEmulator"
      ];
      settings = {
        DBusActivatable = "false";
        StartupWMClass = "com.mitchellh.ghostty";
      };
    };

    # Niri declarative configuration using programs.niri.settings
    # Provided by niri-flake's home-manager module (auto-imported via nixosModules.niri)
    programs.niri.settings = {
      outputs = lib.listToAttrs (
        map (output: {
          inherit (output) name;
          value =
            lib.optionalAttrs (!output.enable) {enable = false;}
            // lib.optionalAttrs (output.mode != null) {inherit (output) mode;}
            // lib.optionalAttrs (output.scale != null) {inherit (output) scale;}
            // lib.optionalAttrs (output.transform != null) {inherit (output) transform;}
            // lib.optionalAttrs (output.position != null) {inherit (output) position;};
        })
        cfg.outputs
      );

      # Input configuration
      input = {
        keyboard.xkb = {
          layout = "eu,de";
          variant = ",";
          options = "grp:alt_shift_toggle,terminate:ctrl_alt_bksp";
          model = "pc104";
        };

        touchpad = {
          tap = true;
          dwt = true;
          natural-scroll = true;
        };

        mouse = {
          accel-speed = 0.0;
          accel-profile = "adaptive";
        };

        focus-follows-mouse = {
          enable = true;
          max-scroll-amount = "0%";
        };

        workspace-auto-back-and-forth = true;
      };

      # Blur quality configuration (v26.04+)
      blur = {
        enable = true;
        passes = 3;
        offset = 1.0;
        noise = 0.1;
        saturation = 1.2;
      };

      # Layout configuration
      layout = {
        gaps = 16;
        center-focused-column = "never";
        always-center-single-column = true;
        default-column-width = {
          proportion = 0.5;
        };

        preset-column-widths = [
          {proportion = 0.33333;}
          {proportion = 0.5;}
          {proportion = 0.66667;}
        ];

        preset-window-heights = [
          {proportion = 0.33333;}
          {proportion = 0.5;}
          {proportion = 0.66667;}
        ];

        # Focus ring and border follow the active Stylix scheme. Stylix runs
        # with autoEnable=false and has no niri target, so the colors are read
        # explicitly; without them niri falls back to its default yellow focus
        # ring on the active window.
        focus-ring = {
          enable = true;
          width = 4;
          active.color = stylixColors.base0D;
          inactive.color = stylixColors.base03;
        };

        border = {
          enable = true;
          width = 2;
          active.color = stylixColors.base0D;
          inactive.color = stylixColors.base03;
        };
      };

      prefer-no-csd = true;

      # Suppress the startup "Important Hotkeys" popup globally.
      hotkey-overlay = {
        skip-at-startup = true;
      };

      # niri spawns xwayland-satellite itself and exports DISPLAY to the
      # session ("listening on X11 socket: :0"). The path is explicit because
      # niri.service's PATH excludes /run/current-system/sw/bin, so a bare-name
      # lookup fails and niri disables Xwayland integration, leaving X11 apps
      # without DISPLAY.
      xwayland-satellite = {
        path = "${inputs.niri.packages.${pkgs.stdenv.hostPlatform.system}.xwayland-satellite-unstable}/bin/xwayland-satellite";
      };

      # Debug configuration for honoring XDG activation requests with invalid serial
      # Cannot be set via programs.niri.settings due to KDL generation limitation
      # See: https://github.com/sodiboo/niri-flake/issues
      # Add manually to ~/.config/niri/config.kdl if needed:
      # debug { honor-xdg-activation-with-invalid-serial; }

      # Environment variables
      environment = {
        TERMINAL = "${terminalPkg}/bin/${cfg.terminal}";
        BROWSER = "${browserPkg}/bin/${cfg.browser}";
        FILEMANAGER = "${fileManagerPkg}/bin/${cfg.fileManager}";
        XCURSOR_THEME = "Bibata-Modern-Classic";
        XCURSOR_SIZE = "24";
      };

      # Cursor configuration
      cursor = {
        theme = "Bibata-Modern-Classic";
        size = 24;
      };

      # Window rules
      window-rules =
        [
          # Default rounded corners and popup blur for all windows
          {
            geometry-corner-radius = {
              top-left = 12.0;
              top-right = 12.0;
              bottom-right = 12.0;
              bottom-left = 12.0;
            };
            clip-to-geometry = true;
            popups = {
              geometry-corner-radius = {
                top-left = 12.0;
                top-right = 12.0;
                bottom-right = 12.0;
                bottom-left = 12.0;
              };
              background-effect = {
                blur = true;
              };
            };
          }
          {
            matches = [
              {title = "^Projector$";}
              {title = "^UxPlay$";}
            ];
            open-fullscreen = true;
          }
          {
            matches = [{app-id = "^scratchpad-.*";}];
            default-column-width = {
              proportion = 0.8;
            };
            open-on-output = "eDP-1";
          }
          {
            matches = [{app-id = "^${cfg.browser}$";}];
            open-on-workspace = "Browser";
          }
          {
            matches = [{app-id = "^(code-url-handler|Code)$";}];
            open-on-workspace = "Code";
          }
          {
            matches = [{app-id = "^pavucontrol$";}];
            default-column-width = {
              fixed = 400;
            };
            open-on-output = "focused";
          }
          {
            matches = [{app-id = "^it\\.mijorus\\.smile$";}];
            default-column-width = {
              fixed = 400;
            };
            open-on-output = "focused";
          }
          {
            matches = [{app-id = "^org\\.gnome\\.Calculator$";}];
            default-column-width = {
              fixed = 400;
            };
            open-on-output = "focused";
          }
          {
            matches = [{app-id = "^nm-connection-editor$";}];
            default-column-width = {
              fixed = 400;
            };
            open-on-output = "focused";
          }
          {
            matches = [{title = "^Picture-in-Picture$";}];
            default-column-width = {
              fixed = 480;
            };
            open-on-output = "focused";
          }
          # Neovim mode-based border colors (title set via vim.opt.titlestring)
          # NORMAL falls through to the Stylix default (base0D, blue)
          {
            matches = [{title = "\\[INSERT\\]";}];
            border.active = {
              color = stylixColors.base0B;
            };
          }
          {
            matches = [
              {title = "\\[VISUAL\\]";}
              {title = "\\[V-LINE\\]";}
              {title = "\\[V-BLOCK\\]";}
            ];
            border.active = {
              color = stylixColors.base0E;
            };
          }
          {
            matches = [{title = "\\[COMMAND\\]";}];
            border.active = {
              color = stylixColors.base09;
            };
          }
          {
            matches = [{title = "\\[REPLACE\\]";}];
            border.active = {
              color = stylixColors.base08;
            };
          }
        ]
        ++ cfg.windowRules;

      # Layer rules for shell components
      layer-rules = [
        # Place awww backdrop surface behind workspace thumbnails in overview
        {
          matches = [{namespace = "^awww-daemonbackdrop$";}];
          place-within-backdrop = true;
        }
        # Blur behind the Walker launcher
        {
          matches = [{namespace = "^launcher$";}];
          background-effect = {
            blur = true;
          };
        }
        # Blur behind the Ironbar pill (namespace set by ironbar itself).
        # Noise and saturation inherit from the global blur config.
        # geometry-corner-radius only shapes the shadow to the pill's
        # 24px CSS radius; layer surfaces cannot report their visual
        # geometry, so the radius must be restated here.
        {
          matches = [{namespace = "^ironbar";}];
          background-effect = {
            blur = true;
          };
          geometry-corner-radius = {
            top-left = 24.0;
            top-right = 24.0;
            bottom-right = 24.0;
            bottom-left = 24.0;
          };
          shadow = {
            enable = true;
            softness = 40;
            spread = 5;
            offset = {
              x = 0;
              y = 5;
            };
            draw-behind-window = true;
            color = "#00000064";
          };
        }
      ];

      # Keybindings imported from keybinds.nix
    };

    # niri-session.target activates after niri.service is ready (WAYLAND_DISPLAY
    # imported before sd_notify READY). Services depending on this target are
    # guaranteed to see WAYLAND_DISPLAY in their environment.
    systemd.user.targets.niri-session = {
      Unit = {
        Description = "Niri Wayland compositor session";
        Requires = ["niri.service"];
        After = ["niri.service"];
        BindsTo = ["graphical-session.target"];
      };
      Install.WantedBy = ["graphical-session.target"];
    };

    # niri-flake cannot express press/release binds: its kdl-leaf action
    # type renders only flat nodes (sodiboo/niri-flake#1703). The Super
    # overview bind is therefore appended as a top-level `include` of a
    # standalone binds file: the main-file parser rejects a second binds
    # node, but included files go through the ConfigPart merge path that
    # accepts them (and later includes win on key conflicts). The include
    # target is a store path so it exists both in the build sandbox for
    # `niri validate` and at runtime. Override the niri-config source
    # directly (mkForce wins over niri-flake's definition of the attribute).
    xdg.configFile."niri-config" = lib.mkIf customShell (lib.mkForce {
      enable = config.programs.niri.finalConfigFile != null;
      target = "niri/config.kdl";
      source = let
        overviewBinds = pkgs.writeText "niri-overview-binds.kdl" ''
          binds {
              Mod {
                  release { spawn "${overviewToggle}/bin/niri-overview-toggle"; }
              }
          }
        '';
      in
        pkgs.runCommand "niri-config-overview.kdl" {
          nativeBuildInputs = [config.programs.niri.package];
          inherit (config.programs.niri) finalConfigFile;
          inherit overviewBinds;
        } ''
          cat "$finalConfigFile" > "$out"
          printf '\ninclude "%s"\n' "$overviewBinds" >> "$out"
          niri validate -c "$out"
        '';
    });

    # niri-flake ships a KDE polkit agent whose portal registration spams
    # journald ("Failed to register with host portal"). Swap in polkit-gnome,
    # the platform-agnostic Wayland-compatible agent.
    # HM's unit submodule is freeform and has no serviceConfig option: a bare
    # serviceConfig attr renders as a literal [serviceConfig] section, which
    # systemd rejects ("Service has no ExecStart") - and because user units
    # shadow /etc/systemd/user, that broken unit also hid niri-flake's working
    # NixOS-side definition. Write real sections, mirroring niri-flake's own
    # wiring (wantedBy/after/partOf) so the agent runs with the niri session.
    systemd.user.services."niri-flake-polkit" = {
      Unit = {
        Description = "PolicyKit Authentication Agent (polkit-gnome)";
        After = ["graphical-session.target"];
        PartOf = ["graphical-session.target"];
      };
      Service = {
        ExecStart = "${pkgs.polkit_gnome}/libexec/polkit-gnome-authentication-agent-1";
        Restart = "on-failure";
        # On an on-demand niri start the agent can race logind session
        # registration and exits with "Cannot determine user of subject". A
        # five-second retry lets the session appear and stays inside the
        # default start-limit window instead of burning six starts in six
        # seconds and landing in start-limit-hit.
        RestartSec = 5;
        TimeoutStopSec = 10;
      };
      Install.WantedBy = ["niri.service"];
    };
  };
}
