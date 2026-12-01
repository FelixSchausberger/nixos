{
  config,
  lib,
  pkgs,
  inputs,
  ...
}: let
  inherit (inputs.self.lib) defaults;
  hostUser =
    if config ? hostConfig && config.hostConfig ? user
    then config.hostConfig.user
    else defaults.system.user;

  # nixos-wizard references pkgs.nixfmt-classic in its postInstall, which was
  # removed from nixpkgs and now throws. Patch the derivation to skip that.
  nixos-wizard-patched = import ../../lib/nixos-wizard.nix {inherit pkgs inputs;};

  # Recovery helpers are store packages on PATH: diffable, visible to
  # `nix why-depends`, and carrying a real shebang. The ISO shell reaches them
  # through the system profile.
  nixosRecoverScript = pkgs.writeShellScriptBin "nixos-recover" ''
    set -e

    echo "NixOS Recovery Tool"
    echo "=================="
    echo "Auto-detecting NixOS installations..."

    # Read the pool name from a ZFS vdev label. Works on a partition and on
    # its LUKS mapper, which is why an encrypted system is unlocked first.
    pool_name_from() {
        zdb -l "$1" 2>/dev/null | sed -n "s/^ *name: '\([^']*\)'$/\1/p" | head -n1
    }

    # The fleet's disko layout names the ESP "boot"; fall back to the first
    # vfat partition on the same disk for systems laid out differently.
    find_boot_partition() {
        local disk="$1" part fallback=""
        for part in "$disk"*; do
            [[ -b "$part" ]] || continue
            [[ "$(blkid -o value -s TYPE "$part" 2>/dev/null || true)" == "vfat" ]] || continue
            if [[ "$(blkid -o value -s PARTLABEL "$part" 2>/dev/null || true)" == "boot" ]]; then
                printf '%s\n' "$part"
                return 0
            fi
            [[ -n "$fallback" ]] || fallback="$part"
        done
        printf '%s\n' "$fallback"
    }

    # Mounting goes through the pool's recorded mountpoints: an altroot import
    # puts root, nix, home and per under /mnt whatever the dataset names are,
    # instead of hard-coding the "eyd" layout.
    mount_nixos_system() {
        local pool_name="$1"
        local boot_part="$2"
        local vdev="$3"

        if zpool list "$pool_name" >/dev/null 2>&1; then
            echo "Pool $pool_name is already imported; refusing to remount it under /mnt" >&2
            return 1
        fi

        echo "Importing ZFS pool $pool_name from $vdev..."
        mkdir -p /mnt
        zpool import -f -R /mnt "$pool_name"
        zfs mount -a 2>/dev/null || true

        if [[ -n "$boot_part" ]]; then
            if mountpoint -q /mnt/boot; then
                echo "/mnt/boot is a ZFS dataset; leaving the ESP unmounted"
            else
                mkdir -p /mnt/boot
                mount "$boot_part" /mnt/boot \
                    || echo "WARN: could not mount $boot_part on /mnt/boot" >&2
            fi
        else
            echo "WARN: no vfat boot partition found on this disk; mount the ESP manually" >&2
        fi

        # Mount virtual filesystems
        mount --rbind /dev /mnt/dev 2>/dev/null || true
        mount --rbind /proc /mnt/proc 2>/dev/null || true
        mount --rbind /sys /mnt/sys 2>/dev/null || true

        local flake_dir=/mnt/per/etc/nixos
        [[ -d "$flake_dir" ]] || flake_dir=/mnt/etc/nixos

        echo
        echo "System successfully mounted at /mnt"
        echo "Next steps:"
        echo "1. Enter system: nixos-enter"
        echo "2. Rebuild: nixos-rebuild switch --flake $flake_dir#hostname"
        echo "3. Or chroot manually: chroot /mnt"
    }

    # Auto-detect NixOS installations
    detect_nixos() {
        echo "Scanning for NixOS installations..."

        local disk part type device pool_name boot_part response
        for disk in /dev/sd? /dev/nvme?n? /dev/vd? /dev/mmcblk?; do
            [[ -b "$disk" ]] || continue
            echo "Checking $disk..."

            for part in "$disk"*; do
                [[ -b "$part" ]] || continue
                type=$(blkid -o value -s TYPE "$part" 2>/dev/null || true)

                device="$part"
                if [[ "$type" == "crypto_LUKS" ]]; then
                    echo "Encrypted partition: $part"
                    read -r -p "Unlock it to look for a ZFS pool? [y/N] " response
                    if [[ ! "$response" =~ ^[Yy]$ ]]; then
                        continue
                    fi
                    if ! cryptsetup open "$part" "recovery-$(basename "$part")"; then
                        echo "WARN: could not unlock $part" >&2
                        continue
                    fi
                    device="/dev/mapper/recovery-$(basename "$part")"
                elif [[ "$type" != "zfs_member" ]]; then
                    continue
                fi

                pool_name=$(pool_name_from "$device")
                if [[ -z "$pool_name" ]]; then
                    echo "WARN: no ZFS pool label on $device" >&2
                    continue
                fi

                boot_part=$(find_boot_partition "$disk")
                echo
                echo "Found NixOS system:"
                echo "  ZFS pool: $pool_name"
                echo "  ZFS device: $device"
                echo "  Boot partition: ''${boot_part:-none}"
                echo
                read -r -p "Mount it at /mnt? [y/N] " response
                if [[ "$response" =~ ^[Yy]$ ]]; then
                    mount_nixos_system "$pool_name" "$boot_part" "$device"
                    return 0
                fi
            done
        done

        echo "No NixOS installations found or none selected."
        return 1
    }

    # Main execution
    if [[ $# -eq 0 ]]; then
        detect_nixos
    else
        echo "Usage: nixos-recover"
        echo "This tool auto-detects and mounts NixOS installations for recovery."
    fi
  '';

  nixosInstallInfoScript = pkgs.writeShellScriptBin "nixos-install-info" ''
    echo "NixOS Installation Information"
    echo "=============================="
    echo
    echo "This system uses disko for declarative disk management."
    echo
    echo "Installation workflow:"
    echo "  1. Configure network (if needed): nmtui"
    echo "  2. Export GitHub token:"
    echo "     export NIX_CONFIG=\"access-tokens = github.com=YOUR_TOKEN\""
    echo "  3. Test install (specify your hostname):"
    echo "     sudo nixos-rebuild test --flake .#<hostname>"
    echo "     (or: nh os test .#<hostname>)"
    echo "  4. Reboot into your new system"
    echo
    echo "Alternative: Install via SSH from dev machine"
    echo "  ssh root@<this-ip> and run the same commands"
    echo
    echo "Available hosts:"
    echo "  desktop           - Desktop workstation (Niri)"
    echo "  m920q             - ThinkCentre homelab server"
    echo "  hp-probook-wsl    - WSL2 environment"
    echo "  surface           - Surface tablet (legacy, opt-in)"
    echo "  hp-probook-vmware - VMware VM (legacy, opt-in)"
    echo
    echo "Documentation:"
    echo "  https://github.com/FelixSchausberger/nixos/wiki/Installation"
  '';
in {
  environment.systemPackages =
    (with pkgs; [
      # Essential recovery tools
      gparted
      testdisk
      ddrescue
      cryptsetup
      zfs

      # Network tools
      curl
      wget
      rsync
      openssh

      # Filesystem tools
      ntfs3g
      exfat
      e2fsprogs
      btrfs-progs

      # Hardware tools
      pciutils
      usbutils
      hdparm
      smartmontools

      # System tools
      htop
      iotop
      tree
      file

      # Development basics
      git
      vim

      # Workstation + collaboration
      firefox
      vscode
      discord

      # Development toolchains
      docker
      docker-compose
      nodejs
      python3
      go

      # Terminal utilities
      tmux
      fzf
      ripgrep
      fd
      bat
      eza

      # Media & graphics
      vlc
      gimp

      # Office & archives
      libreoffice
      p7zip
      unzip

      # Installation tools
      nh
    ])
    ++ [
      nixos-wizard-patched
      nixosRecoverScript
      nixosInstallInfoScript
    ];

  services.openssh = {
    enable = true;
    settings = {
      PermitRootLogin = "yes";
      PasswordAuthentication = false;
      KbdInteractiveAuthentication = false;
    };
  };

  networking = {
    networkmanager.enable = true;
    firewall.enable = lib.mkForce false;
  };

  users.users.rescue = {
    isNormalUser = true;
    description = "Recovery User";
    extraGroups = [
      "wheel"
      "networkmanager"
      "disk"
    ];
    hashedPasswordFile = config.sops.secrets."private/password-hash".path;
  };

  users.users.${hostUser}.extraGroups = ["docker"];

  virtualisation = {
    docker = {
      enable = true;
      enableOnBoot = false;
    };

    libvirtd = {
      enable = true;
      qemu = {
        package = pkgs.qemu_kvm;
        runAsRoot = false;
      };
    };
  };

  programs.dconf.enable = true;
}
