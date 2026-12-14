# NixOS Installer ISO

Custom NixOS installation ISOs with all necessary tools and configuration pre-loaded.

## ISO Variants

This repository provides **two installer ISO variants** optimized for different use cases:

### Minimal ISO (Fast Rebuilds)

**Build command:**

```bash
nix build .#installer-iso-minimal
```

**Characteristics:**

- **Size**: ~1.5GB (65% smaller than full)
- **Build time**: 10-15 minutes with cache
- **Use for**: Testing installation scripts, development iteration
- **Includes**: Essential installation tools only
  - Core editors (vim, nano)
  - Disk utilities (parted, gptfdisk)
  - Network tools (curl, wget)
  - Installation scripts (install-nixos.sh, nixos-wizard)
  - Git for repository operations

### Full ISO (Comprehensive)

**Build command:**

```bash
nix build .#installer-iso-full
```

**Characteristics:**

- **Size**: ~4.2GB
- **Build time**: 20-30 minutes with cache
- **Use for**: Actual system installations, recovery operations
- **Includes**: Complete recovery environment
  - All minimal ISO tools
  - GUI applications (Firefox, VS Code, Discord)
  - Development toolchains (Docker, Node.js, Python, Rust, Go)
  - Office suite (LibreOffice)
  - Media tools (VLC, GIMP)
  - Full system diagnostic suite

### Which Should I Use?

| Scenario | Recommended ISO |
| ---------- | ---------------- |
| Testing disko configurations | Minimal |
| Developing install-nixos.sh script | Minimal |
| Quick VM installation testing | Minimal |
| Fresh system installation | Full |
| System recovery/rescue | Full |
| Need development tools during install | Full |

## Common Features (Both Variants)

- **Pre-loaded Configuration**: Full NixOS configuration available at `/per/etc/nixos`
- **SSH Access**: Root SSH access with pre-configured authorized keys
- **Installation Tools**: Unified `install-nixos.sh` script with hardware auto-detection
- **Network Tools**: NetworkManager (nmtui) for easy network setup
- **All Filesystems**: Support for ZFS, ext4, btrfs, xfs, and NTFS

## Building the ISO

The ISO will be available at `result/iso/*.iso` after building.

### Wireless-Only Targets

The live image ships `wpa_supplicant`, `iw` and `dhcpcd`, so `nmtui` can join
a network by hand. To remove the console typing entirely, bake WiFi profiles
into the image at build time. Credentials never enter the repository: they
come from a build-time file through an impure evaluation, and CI (pure builds)
produces the plain image.

Create a file with the fleet SSID's credentials (`PrettyFlyForAWiFi=<psk>`,
matching the profile in `modules/system/wifi.nix`), then:

```bash
NIXOS_INSTALLER_WIFI_FILE=/path/to/wifi.conf \
  nix build --impure .#installer-iso-minimal
```

The build seeds `/run/secrets/wifi/env` at boot with the PSK the fleet's
NetworkManager profile substitutes, so the unmodified profile authenticates
on the live image (sops cannot provide that file without a host key). A
`wifi-unblock` oneshot clears firmware soft-blocks before NetworkManager
starts. Ethernet targets never need any of this.
`mrvl/pcie8897_uapsta.bin` is shipped uncompressed for Surface-class Marvell
88W8897 adapters, whose firmware the live kernel cannot decompress from the
zstd blob in `linux-firmware`; `cfg80211.ieee80211_regdom=DE` keeps the card
out of world-roaming, where mwifiex returns zero scan results.

## Preparing Installation Media

### USB Drive (Linux)

```bash
# Find your USB drive (be careful to select the correct device!)
lsblk

# Write ISO to USB (replace /dev/sdX with your USB device)
sudo dd if=result/iso/nixos-minimal-*.iso of=/dev/sdX bs=4M status=progress conv=fsync
```

### USB Drive (Windows)

Use tools like:

- Rufus: <https://rufus.ie/>
- balenaEtcher: <https://www.balena.io/etcher/>

### VMware

Mount the ISO directly in VMware Workstation Pro:

1. Create new VM
2. Choose "Installer disc image file (iso)"
3. Browse to the ISO file
4. Ensure Firmware Type is set to **UEFI** (not BIOS)

## Booting the Installer

1. **Boot from USB/ISO**
2. **Wait for boot** - You'll see the NixOS Installation Environment welcome screen
3. **Login as root** (no password required)

## Network Setup

### Wired Connection

Wired connections should work automatically via DHCP.

### WiFi Setup

```bash
# Use NetworkManager TUI
nmtui

# Or command line
nmcli device wifi list
nmcli device wifi connect "SSID" password "PASSWORD"
```

## SSH Access (Optional)

If you configured SSH keys in `hosts/installer/authorized_keys`:

```bash
# Find the installer's IP address
ip addr show

# From another machine
ssh root@<installer-ip>
```

## Installation Process

### Quick Installation (Recommended)

The interactive installer auto-detects your hardware:

```bash
sudo /per/etc/nixos/tools/scripts/install-nixos.sh
```

Follow the prompts to:

1. Select target disk
2. Choose host configuration
3. Confirm installation

### Manual Installation

Specify everything via command line:

```bash
# List available disks
lsblk

# Install with specific options
sudo /per/etc/nixos/tools/scripts/install-nixos.sh --host m920q --disk /dev/sda --yes

# Available hosts:
#   desktop - Desktop PC with AMD RX 6700XT (ext4)
#   surface - Surface tablet/laptop (ext4)
#   m920q   - Homelab server (ZFS with impermanence)
```

### Advanced: Custom Disko Configuration

For advanced users who need custom partitioning:

```bash
# Edit disko configuration
cd /per/etc/nixos
nano hosts/<hostname>/disko/disko.nix

# Run disko-install manually
nix run 'github:nix-community/disko#disko-install' -- \
  --flake ".#<hostname>" \
  --disk main /dev/sda
```

## What Gets Installed

The `install-nixos.sh` script:

1. **Partitions** the disk using the disko configuration
2. **Formats** filesystems (ZFS/ext4/btrfs depending on host)
3. **Mounts** all filesystems at `/mnt`
4. **Installs** NixOS from the flake configuration
5. **Configures** bootloader (systemd-boot with UEFI)

## Post-Installation

After installation completes:

1. **Reboot**:

   ```bash
   reboot
   ```

2. **Remove installation media** when prompted

3. **First boot setup**:

   ```bash
   # Set user password
   passwd schausberger

   # Configure secrets (if using sops)
   # See Wiki: Secret Management
   ```

## Troubleshooting

### Installation Fails

Check the disko configuration:

```bash
cat /per/etc/nixos/hosts/<hostname>/disko/disko.nix
```

Ensure disk ID is correct (change `by-id/changeme` to actual disk ID).

### Network Issues

```bash
# Check network interfaces
ip link

# Restart NetworkManager
systemctl restart NetworkManager

# Manual DHCP
dhcpcd <interface>
```

### VMware: BIOS vs UEFI

If installation fails in VMware, ensure VM firmware is set to **UEFI**:

- VM Settings → Options → Boot Options → Firmware Type → UEFI

### Disk Not Found

```bash
# List all disks
lsblk -o NAME,SIZE,MODEL,TYPE

# List by-id paths
ls -l /dev/disk/by-id/
```

## Available Commands

The installer includes these helper scripts:

- `install-nixos.sh` - Unified installation script (interactive/CLI)
- `nixos-install-info` - Show installation documentation
- `nixos-recover` - Auto-detect and mount existing NixOS installations

## Documentation

Full documentation available:

- Installation Guide: <https://github.com/FelixSchausberger/nixos/wiki/Installation>
- Secret Management: <https://github.com/FelixSchausberger/nixos/wiki/Secret-Management>
- Emergency Recovery: <https://github.com/FelixSchausberger/nixos/wiki/Emergency-Recovery>

## Adding SSH Keys

To enable SSH access in the installer, add a public key to the
authorized_keys file:

```bash
# On your development machine
cat ~/.ssh/id_ed25519.pub > /per/etc/nixos/hosts/installer/authorized_keys

# Rebuild the ISO
nix build .#installer-iso-minimal
```

**Note**: Only public keys belong here; the file is tracked in the
repository. Private key material never enters the repository or the ISO:
the key flows behind an installation are described in `ssh_keys/README.md`.

## Customization

The installer configuration is in `hosts/installer/default.nix`. You can:

- Add additional packages to `environment.systemPackages`
- Configure WiFi credentials (via sops secrets)
- Modify the welcome banner in `installerWelcome` activation script
- Customize ISO name via `image.fileName`

After making changes, rebuild:

```bash
nix build .#installer-iso-minimal
# or .#installer-iso-full
```
