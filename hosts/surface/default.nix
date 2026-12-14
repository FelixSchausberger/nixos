# Surface Pro configuration with Stylix theming
{
  inputs,
  config,
  pkgs,
  lib,
  ...
}: let
  hostLib = import ../lib.nix;
  hostName = "surface";
  hostInfo = inputs.self.lib.hosts.${hostName};

  # Maintenance alerts and comin's downgrade alert page the same homelab topic.
  homelabAlertsUrl = "http://${inputs.self.lib.hosts.m920q.tailnetIp}:2586/homelab-alerts";
in {
  imports =
    [
      ./disko.nix
      ../shared-gui.nix
      inputs.stylix.nixosModules.stylix
      ../../modules/system/stylix-catppuccin.nix
      ../../modules/system/specialisations.nix
      ../../modules/system/performance-profiles.nix
      ../../modules/system/tailscale.nix
      # Log shipping (client half): pushes this host's journald to the m920q
      # Loki through Grafana Alloy.
      ../../modules/system/homelab/logging.nix

      # Surface-specific hardware module
      inputs.nixos-hardware.nixosModules.microsoft-surface-pro-intel
    ]
    ++ hostLib.wmModules hostInfo.wms;

  # Host-specific configuration using centralized host mapping
  hostConfig = {
    inherit hostName;
    inherit (hostInfo) isGui;
    inherit (hostInfo) wms;
    # user and system use defaults from lib/defaults.nix

    zellijAutoAttach.sessionName = "surface";

    # Surface-specific specialisations focused on performance profiles
    specialisations = {
      # Power-saving mode for battery life
      power-saving = {
        wms = null; # Inherit from parent (niri)
        profile = "power-saving";
      };

      # Performance mode when docked/charging
      performance = {
        wms = null; # Inherit from parent (niri)
        profile = "productivity";
      };
    };
  };

  modules.system.stylix-catppuccin.enable = true;

  modules.system.maintenance = {
    enable = true;
    monitoring = {
      enable = true;
      alerts = true;
      ntfyUrl = homelabAlertsUrl;
    };
  };

  # Ship this host's journal to the homelab Loki over the tailnet. The
  # fully-qualified name keeps the push on tailscale0: a LAN resolver outside
  # the aggregator's clientSources must not be able to answer the short name.
  modules.system.homelab.logging.shipEndpoint = "http://${inputs.self.lib.hosts.m920q.tailnetFqdn}:3100";

  # Pull-based GitOps: converge to main automatically, alert on downgrades
  modules.system.comin = {
    enable = true;
    alertNtfyUrl = homelabAlertsUrl;
  };

  # ZFS requires a per-host hostId; the shared default in modules/system/network.nix
  # must never repeat across ZFS hosts (pool import ownership conflicts).
  networking.hostId = lib.mkForce "4903fe7e";

  # The Marvell 88W8897 stays in world roaming without an explicit regulatory
  # domain, where mwifiex returns zero scan results and iwd fails activation
  # with CMD_TRIGGER_SCAN: Operation not supported. A runtime iw reg set only
  # holds until reboot. cfg80211 is a loadable module here, so a kernel
  # command-line cfg80211.* parameter is ignored; the modprobe option sets the
  # domain whenever the module loads. The kernelParams entry stays for kernels
  # that build cfg80211 in.
  boot.kernelParams = ["cfg80211.ieee80211_regdom=DE"];
  boot.extraModprobeConfig = "options cfg80211 ieee80211_regdom=DE";

  # mwifiex registers late, so udev's predictable rename raced with the WiFi
  # stack and the interface name flipped between boots (mlan0 vs wlp1s0).
  # Everything binds by SSID, so pin the stable kernel name instead.
  networking.usePredictableInterfaceNames = false;

  # Cold boots leave iwd stuck in its first autoconnect_quick: it never
  # transitions to a scanning autoconnect on its own, so a restart (or two)
  # is what finally brings the link up. Retry the restart up to three times
  # at 90s intervals, which covers the observed firmware-settling window.
  systemd.services.wifi-boot-guard = {
    description = "Restart iwd until WiFi is connected after boot";
    wantedBy = ["multi-user.target"];
    after = ["NetworkManager.service"];
    requires = ["NetworkManager.service"];
    path = [pkgs.networkmanager pkgs.systemd pkgs.coreutils pkgs.bash];
    serviceConfig = {
      Type = "oneshot";
      TimeoutStartSec = "600";
    };
    script = ''
      for attempt in 1 2 3; do
        sleep 90
        if nmcli -t -f DEVICE,TYPE,STATE device status | grep -q '^.*:wifi:connected$'; then
          exit 0
        fi
        echo "WiFi not connected after boot; restarting iwd (attempt $attempt)" >&2
        systemctl restart iwd
      done
      # Verify the third restart instead of restarting a fourth unverified time.
      sleep 90
      if nmcli -t -f DEVICE,TYPE,STATE device status | grep -q '^.*:wifi:connected$'; then
        exit 0
      fi
      nmcli -t -f DEVICE,TYPE,STATE device status | grep '^.*:wifi:' || true
    '';
  };

  # iwd's known-network store is on the ephemeral root by default, so after
  # every boot it has nothing to quick-connect to and depends on a scan it may
  # never issue. Persist it like the rest of the per-host state.
  environment.persistence."/per".directories = [
    {
      directory = "/var/lib/iwd";
      user = "root";
      group = "root";
      mode = "0700";
    }
  ];

  # Force stable LTS kernel to avoid Rust compilation issues in newer kernels
  # The nixos-hardware surface module may try to use a newer kernel
  boot.kernelPackages = pkgs.lib.mkForce pkgs.linuxPackages;

  # Override vaapiIntel with enableHybridCodec
  nixpkgs.config.packageOverrides = pkgs: {
    vaapiIntel = pkgs.vaapiIntel.override {enableHybridCodec = true;};
  };

  # Configure additional OpenGL packages
  hardware.graphics = {
    extraPackages = with pkgs; [
      intel-media-driver # LIBVA_DRIVER_NAME=iHD
      libva-vdpau-driver
      libvdpau-va-gl
      libcamera # Camera support
      libwacom-surface # Better stylus and touch support
      linux-firmware
      microcode-intel
    ];
  };

  # nixos-hardware surface module and performance-profiles.nix both set
  # services.tlp.enable via lib.mkDefault (priority 1000), causing a merge conflict
  # in the power-saving specialisation. Surface manages power via power-profiles-daemon.
  services.tlp.enable = lib.mkForce false;

  # Tailscale for fixed reachability across networks (MagicDNS). The shared
  # reusable key comes from sops; the expiry mirrors m920q's tracking so the
  # rotation reminder covers both nodes.
  sops.secrets."tailscale/auth-key" = {};
  modules.system.homelab.tailscale = {
    enable = true;
    authKeyFile = config.sops.secrets."tailscale/auth-key".path;
    authKeyExpires = "2027-01-14";
  };
}
