# Defines the hostConfig NixOS module option shared across all hosts.
# All system and home modules receive hostConfig and self-guard with lib.mkIf
# rather than relying on top-level enable flags.
{
  lib,
  config,
  inputs,
  ...
}: let
  inherit (inputs.self.lib) defaults;

  # Shared by performanceProfile and the per-specialisation profile override,
  # so the two enums cannot drift apart.
  performanceProfiles = [
    "default"
    "gaming"
    "productivity"
    "power-saving"
    "server-efficiency"
  ];
in {
  imports = [
    ../modules/system
    ../modules/system/sops-common.nix
    ../modules/system/wifi.nix
    inputs.sops-nix.nixosModules.sops
  ];

  options.hostConfig = lib.mkOption {
    type = lib.types.submodule {
      options = {
        hostName = lib.mkOption {
          type = lib.types.str;
          description = "The hostname for this system";
        };

        user = lib.mkOption {
          type = lib.types.str;
          default = defaults.system.user;
          description = "Primary user for this system";
        };

        wms = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [];
          description = "List of window managers/desktop environments to enable";
          example = ["niri"];
        };

        isGui = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Whether this host enables a graphical session";
        };

        autoStartSession = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = ''
            Whether the graphical session is started automatically at boot by a
            display manager. Set to false for hosts that keep the GUI stack
            available but start the session on demand (e.g. when a projector is
            hotplugged). Only meaningful when isGui is true.
          '';
        };

        guiApps = lib.mkOption {
          type = lib.types.bool;
          default = config.hostConfig.isGui && config.hostConfig.autoStartSession;
          description = ''
            Whether to configure GUI applications and their integrations
            (extended editor and language packs, extended icon sets). Defaults
            to a managed desktop: a GUI host whose session starts automatically.
            A host that keeps the GUI stack but starts it on demand should not
            carry a desktop application set.
          '';
        };

        isWsl = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Whether this host runs inside Windows Subsystem for Linux (disables greetd and other bare-metal features)";
        };

        zellijAutoAttach = lib.mkOption {
          type = lib.types.submodule {
            options = {
              enable = lib.mkOption {
                type = lib.types.bool;
                default = true;
                description = "Auto-attach to Zellij on interactive logins";
              };

              enableLocal = lib.mkOption {
                type = lib.types.bool;
                default = false;
                description = "Also auto-attach outside SSH, i.e. in every local interactive shell (hosts such as WSL have no SSH_CONNECTION on their own terminals)";
              };

              sessionName = lib.mkOption {
                type = lib.types.nullOr lib.types.str;
                default = null;
                description = "Zellij session name to attach to (null = disabled)";
              };
            };
          };
          default = {
            enable = true;
            enableLocal = false;
            sessionName = null;
          };
          description = "Zellij interactive-shell auto-attach configuration";
        };
        autoLogin = lib.mkOption {
          type = lib.types.nullOr (
            lib.types.submodule {
              options = {
                enable = lib.mkOption {
                  type = lib.types.bool;
                  default = false;
                  description = "Enable automatic login";
                };

                user = lib.mkOption {
                  type = lib.types.str;
                  description = "User to automatically log in";
                };
              };
            }
          );
          default = null;
          description = "Auto-login configuration";
        };

        performanceProfile = lib.mkOption {
          type = lib.types.enum performanceProfiles;
          default = "default";
          description = "Performance profile for this system";
        };

        specialisations = lib.mkOption {
          type = lib.types.attrsOf (
            lib.types.submodule (_: {
              options = {
                wms = lib.mkOption {
                  type = lib.types.nullOr (lib.types.listOf lib.types.str);
                  default = null;
                  description = "Window managers for this specialisation (null = inherit from parent)";
                };

                profile = lib.mkOption {
                  type = lib.types.enum performanceProfiles;
                  default = "default";
                  description = "Performance profile for this specialisation";
                };

                extraConfig = lib.mkOption {
                  type = lib.types.deferredModule;
                  default = {};
                  description = "Additional NixOS configuration for this specialisation";
                };
              };
            })
          );
          default = {};
          description = "Specialisation definitions for this host";
        };
      };
    };
    description = "Host-specific configuration options";
  };

  config = let
    cfg = config.hostConfig;
  in {
    # The single source for the module argument. hosts/default.nix no longer
    # passes a second copy through specialArgs, so option-resolved values and
    # specialisation overrides reach system modules, and ISO builds see the
    # same option they do.
    _module.args = {inherit (config) hostConfig;};

    # Set networking hostname
    networking.hostName = cfg.hostName;

    # EurKey first, German second, toggled with Alt+Shift. The Wayland
    # compositors set the same layout for their sessions; this covers the
    # console, the tuigreet greeter and X11 applications.
    services.xserver.xkb = {
      layout = lib.mkDefault "eu,de";
      variant = lib.mkDefault ",";
      options = lib.mkDefault "grp:alt_shift_toggle,terminate:ctrl_alt_bksp";
      model = lib.mkDefault "pc104";
    };
    console.useXkbConfig = lib.mkDefault true;

    # Basic hardware graphics configuration
    hardware.graphics = lib.mkDefault {
      enable = true;
      enable32Bit = true;
    };

    # trippy traces with raw sockets and Linux has no unprivileged tracing mode
    # (macOS-only), so programs.trippy installs a security.wrappers entry whose
    # file carries cap_net_raw and which raises it into the ambient set before
    # exec; `trip` then traces without sudo. security.wrappers injects
    # /run/wrappers/bin ahead of the profile bins via environment.extraInit, so
    # no package entry is needed - for shells that source /etc/profile, not for
    # systemd units.
    programs.trippy.enable = true;

    # Ensure configuration repo is in persistent location for ZFS impermanence
    system.activationScripts.checkConfigLocation =
      lib.mkIf (lib.hasAttr "persistence" config.environment)
      {
        text = ''
          EXPECTED_PATH="${defaults.paths.nixosConfig}"
          if [ ! -d "$EXPECTED_PATH" ]; then
            echo "WARNING: NixOS configuration not found at $EXPECTED_PATH" >&2
            echo "With ZFS impermanence, the config should be in the persistent /per directory." >&2
            echo "Current config will be lost on reboot!" >&2
            echo "" >&2
            echo "To fix this, run:" >&2
            echo "  git clone https://github.com/FelixSchausberger/nixos.git $EXPECTED_PATH" >&2
            echo "  cd $EXPECTED_PATH" >&2
            echo "  sudo nixos-rebuild test --flake .#${cfg.hostName}" >&2
          fi
        '';
      };
  };
}
