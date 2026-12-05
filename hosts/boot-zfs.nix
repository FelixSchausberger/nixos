# Shared boot profile for ZFS hosts with systemd-boot boot counting and initrd rollback.
# Provides consistent boot-time behavior for impermanence-based machines.
{
  config,
  lib,
  pkgs,
  ...
}: {
  config = {
    boot = {
      loader = {
        systemd-boot = {
          enable = true;
          editor = true; # Allow recovery by passing init=/bin/sh
          consoleMode = "max";
          # The ESP is small (~500MiB on the fleet) and each generation's
          # kernel + initrd reaches ~80MiB on GPU hosts, so a long menu cannot
          # fit: once the partition is full the installer cannot write the new
          # entry and no generation becomes bootable. mkDefault so a host with
          # more ESP space can raise it.
          configurationLimit = lib.mkDefault 4;

          # Boot counting: if a new generation fails to boot to a usable state
          # (drops to emergency/rescue), systemd-boot auto-rolls back to the
          # last-known-good entry on the next boot. A boot is only marked "good"
          # after boot-complete.target is reached, so a wedged boot is never
          # cached as usable. This is the native NixOS answer to failing over
          # to the previous working generation.
          bootCounting = {
            enable = true;
            tries = 3;
          };

          # No static emergency/rescue entries. An extra entry cannot embed the
          # current generation's init path without recursing through
          # system.build.toplevel, and a stale kernel/initrd copy competes with
          # configurationLimit on the small ESP. Use the enabled editor (e at
          # the menu) to append systemd.unit=rescue.target or
          # systemd.unit=emergency.target to a real generation; a separate
          # rescue system on another drive covers a broken rpool/ESP.
        };

        efi = {
          canTouchEfiVariables = true;
          efiSysMountPoint = "/boot"; # Adjust if your ESP is mounted elsewhere
        };

        timeout = 5; # Non-zero so Space-menu / editor is reachable for one-shot debug without Space-hold timing
      };

      # Use default LTS kernel (automatically compatible with ZFS stable)
      kernelPackages = lib.mkDefault pkgs.linuxPackages;

      # Ensure ZFS kernel module matches userspace tools
      zfs = {
        package = pkgs.zfs.override {
          # Use the same kernel sources as our kernelPackages
          inherit (config.boot.kernelPackages) kernel;
        };
        extraPools = ["rpool"];
      };

      supportedFilesystems = [
        "ntfs"
        "zfs"
      ];

      initrd = {
        # systemd.enable was removed in nixos 26.11: the scripted initrd is
        # gone and the systemd initrd is the only mode, so these services
        # live under the (now unconditional) boot.initrd.systemd module.
        systemd.services = {
          reset-root = {
            description = "Reset root filesystem to blank snapshot";
            wantedBy = ["initrd.target"];
            after = ["zfs-import.target"];
            before = ["sysroot.mount"];
            path = [pkgs.zfs];
            unitConfig.DefaultDependencies = "no";
            serviceConfig.Type = "oneshot";
            script = "zfs rollback -r rpool/eyd/root@blank";
          };

          enable-autotrim = {
            description = "Enable ZFS autotrim";
            wantedBy = ["initrd.target"];
            after = ["zfs-import.target"];
            before = ["sysroot.mount"];
            path = [pkgs.zfs];
            unitConfig.DefaultDependencies = "no";
            serviceConfig.Type = "oneshot";
            script = "zpool set autotrim=on rpool";
          };
        };
      };

      kernelParams = [
        "nohibernate"
        "console=tty1"
        "systemd.show_status=true"
      ];

      plymouth = {
        enable = false;
      };
    };

    services.zfs = {
      autoScrub.enable = true;
      autoSnapshot.enable = true;

      zed = {
        settings = {
          ZED_DEBUG_LOG = "/var/log/zed.debug";
          ZED_IGNORE_EID = "1";
          ZED_IGNORED_HISTORY = "1";
        };
      };
    };

    systemd.services = {
      zfs-zed = {
        unitConfig = {
          StartLimitIntervalSec = "0";
        };
        serviceConfig = {
          Restart = "always";
          RestartSec = "5s";
        };
      };

      # Ensure proper ordering with ZFS
      system-systemd-swap = {
        after = [
          "zfs.target"
          "zfs-mount.service"
        ];
        requires = [
          "zfs.target"
          "zfs-mount.service"
        ];
      };

      nsncd = {
        after = [
          "zfs.target"
          "systemd-swap.target"
        ];
        requires = [
          "zfs.target"
          "systemd-swap.target"
        ];
      };
    };
  };
}
