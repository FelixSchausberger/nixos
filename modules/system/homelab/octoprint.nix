# OctoPrint control stack for the Prusa MK3S+ attached to this host over USB:
# loopback-bound web API consumed by Home Assistant, web UI on a Tailscale
# Serve port, serial device pinned by-id.
#
# Architecture:
#   - The printer stays its factory 8-bit Einsy machine: it has no radio, so
#     zigbee/matter paths do not apply, and OctoPrint is the serial and web
#     gateway. The device path is the systemd by-id entry (it contains the
#     printer's serial number, printed on its frame), so a re-plug cannot move
#     the printer to a different tty number; the upstream nixpkgs unit already
#     puts the daemon into the dialout group these nodes use, so no udev rule.
#   - serial.autoconnect stays false: OctoPrint opens the device only when a
#     client connects it, never at service start, so deploys and reboots never
#     touch a print running from the printer's own LCD.
#   - Loopback bind only: Home Assistant polls 127.0.0.1 from this host, and
#     the UI is tailnet-only behind Tailscale Serve. Serve clients arrive from
#     the tailnet subnet, which ipCheck otherwise warns about as a remote
#     address, so the subnet is trusted here.
#   - The state dir is created under the /per mount source so the ordering
#     against the impermanence bind mounts cannot shadow it (the same
#     workaround as jellyfin.nix), while OctoPrint itself keeps the module
#     default /var/lib/octoprint behind the bind mount.
{
  config,
  inputs,
  lib,
  pkgs,
  ...
}: let
  cfg = config.modules.system.homelab.octoprint;
  hl = config.modules.system.homelab;

  stateDir = config.services.octoprint.stateDir;

  tailscaleServe = import ../../../lib/tailscale-serve.nix {inherit pkgs;};

  # Ports already claimed by other Tailscale Serve frontends on this host.
  servePorts = [
    hl.zellijWeb.httpsPort
    hl.opencodeWeb.httpsPort
    hl.homepage.httpsPort
    hl.monitoring.prometheusHttpsPort
    hl.vaultwarden.httpsPort
    hl.smartHome.httpsPort
    hl.smartHome.frontendHttpsPort
  ];
in {
  options.modules.system.homelab.octoprint = {
    enable = lib.mkEnableOption "OctoPrint for the MK3S+ printer attached over USB";

    port = lib.mkOption {
      type = lib.types.port;
      default = inputs.self.lib.homelabPorts.octoprint;
      description = "OctoPrint loopback HTTP port";
    };

    httpsPort = lib.mkOption {
      type = lib.types.port;
      default = 8451;
      description = "Tailscale Serve HTTPS port for the OctoPrint UI";
    };

    serialDevice = lib.mkOption {
      type = lib.types.str;
      default = "/dev/serial/by-id/usb-Prusa_Research__prusa3d.com__Original_Prusa_i3_MK3_CZPX2321X004XK87560-if00";
      description = ''
        Serial device of the MK3S+ printer USB line (USB-B port on the
        Einsy board to a host USB-A port). Defaults to the systemd by-id
        path so a re-plug never changes the device number.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = cfg.httpsPort != cfg.port && !(builtins.elem cfg.httpsPort servePorts);
        message = "modules.system.homelab.octoprint.httpsPort must differ from cfg.port and the other Tailscale Serve fronts (zellij-web, opencode-web, homepage, prometheus, vaultwarden, home assistant, zigbee2mqtt frontend)";
      }
    ];

    # Homepage's card widgets authenticate with the primary user's API key.
    # OctoPrint's global api.key still works but logs a deprecation warning on
    # every call and stops working in 1.13.0, so the key is written into
    # users.yaml instead. The printer account remains for Home Assistant and
    # manual UI logins.
    sops.secrets."octoprint/user" = {};
    sops.secrets."octoprint/password" = {};
    # The preStart below writes this value into the primary user's API key
    # field in users.yaml, so the sops file is the single source and a rotation
    # reaches both ends.
    sops.secrets."octoprint/api-key" = {
      owner = "octoprint";
      mode = "0400";
      restartUnits = ["octoprint.service"];
    };

    services.octoprint = {
      enable = true;
      # nixpkgs carries OctoPrint 2.0.1, so the vendored package set that
      # bridged the 1.11 channel gap is gone. The one local delta was
      # gcode-thumbnail-tool, imported when OctoPrint extracts GCODE
      # thumbnails: without it the service logs an ImportError at every start
      # and its health check reports the tool unavailable. nixpkgs has no
      # package for it, so it rides in through the plugins hook, which builds
      # it into the same Python environment OctoPrint runs in.
      plugins = ps: [
        (ps.buildPythonPackage rec {
          pname = "gcode-thumbnail-tool";
          version = "0.1.4";
          format = "pyproject";

          src = pkgs.fetchFromGitHub {
            owner = "OctoPrint";
            repo = "gcode-thumbnail-tool";
            rev = version;
            hash = "sha256-X5b9bvQGRLUQyfaQARKEfFdOteOiVZydCwZQrUhzxTs=";
          };

          nativeBuildInputs = [ps.setuptools];
          propagatedBuildInputs = [ps.pillow];

          doCheck = false;
        })
      ];
      # Only the loopback and Tailscale-serve fronts reach the API; the nixpkgs
      # module applies server.host only when non-null, and OctoPrint's default
      # bind is 0.0.0.0.
      host = "127.0.0.1";
      inherit (cfg) port;
      # With autoconnect off the service never opens the serial device on its
      # own: deploys, reboots and restarts are invisible to the printer until a
      # client (HA action or the UI) connects it.
      extraConfig = {
        serial = {
          port = cfg.serialDevice;
          autoconnect = false;
        };
        server.ipCheck.trustedSubnets = ["100.64.0.0/10"];
      };
    };

    # Home Assistant RSS alone is in the gigabyte range; cap OctoPrint the same
    # way so a runaway plugin cannot evict immich/jellyfin on the 16 GB host
    # (the same protection pattern as jellyfin.nix/smart-home.nix).
    systemd.services = {
      # The upstream module merges its generated settings into config.yaml at
      # every start; this runs after that merge and sets only the primary
      # user's API key in users.yaml, leaving the rest of the imperative
      # profile store untouched. yq reads the secret through the environment
      # rather than argv, and the service user owns the secret and both files.
      #
      # The same merge disables the built-in softwareupdate and pluginmanager
      # plugins: both create pip callers at startup, and the Nix Python
      # environment is read-only, so they can neither install nor use --user
      # and log an ERROR on every start. OctoPrint and its plugins are managed
      # by the flake; the append preserves any UI-disabled plugins.
      octoprint.preStart = lib.mkAfter ''
        if [ -f ${stateDir}/users.yaml ]; then
          export OCTOPRINT_API_KEY="$(${pkgs.coreutils}/bin/cat ${config.sops.secrets."octoprint/api-key".path})"
          ${pkgs.yq-go}/bin/yq -i '.${inputs.self.lib.user}.apikey = strenv(OCTOPRINT_API_KEY)' ${stateDir}/users.yaml
          ${pkgs.coreutils}/bin/chmod 600 ${stateDir}/users.yaml
        fi
        ${pkgs.yq-go}/bin/yq -i '.plugins._disabled = (((.plugins._disabled // []) + ["softwareupdate", "pluginmanager"]) | unique)' ${stateDir}/config.yaml
        # OctoPrint 2.0 flags the legacy global API key as a health warning.
        # Home Assistant authenticates with its own app key and Homepage with
        # the per-user key above, so the global key is removed on every start.
        ${pkgs.yq-go}/bin/yq -i 'del(.api.key)' ${stateDir}/config.yaml
      '';

      octoprint.serviceConfig = {
        MemoryMax = "800M";
        MemoryHigh = "600M";
      };

      tailscale-serve-octoprint = lib.mkIf hl.caddyProxy.enable (
        tailscaleServe {
          name = "tailscale-serve-octoprint";
          description = "Expose the OctoPrint UI via Tailscale Serve";
          inherit (cfg) httpsPort;
          upstreamPort = cfg.port;
          after = ["octoprint.service"];
          wants = ["octoprint.service"];
        }
      );
    };

    # State directories survive reboots on the impermanence host. The tmpfiles
    # rule creates the dir under the mount source directly so the ordering
    # against the impermanence bind mounts cannot shadow it (the same
    # workaround as jellyfin.nix); the upstream module adds its own rule for
    # the /var/lib path, which only chowns the bind target.
    systemd.tmpfiles.rules = [
      "d /per/var/lib/octoprint 0700 octoprint octoprint -"
    ];

    environment.persistence."/per".directories = [
      {
        directory = "/var/lib/octoprint";
        user = "octoprint";
        group = "octoprint";
        mode = "0700";
      }
    ];
  };
}
