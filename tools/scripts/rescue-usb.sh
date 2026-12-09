#!/usr/bin/env bash
# Write the portable recovery ISO to a USB and refresh its UEFI entry.
#
# The image is written raw: the ISO's own MBR and EFI partition are the boot
# layout, so hand-partitioning the stick would break it. The script refuses a
# device that is mounted, holds a ZFS member, or is too small, prints the
# model/serial/size, and asks for confirmation. After the write it re-creates
# the "Rescue Portable ISO" efibootmgr entry because the ISO's MBR disk
# signature and partition offsets can change between builds.
set -euo pipefail

usage() {
	cat >&2 <<'EOF'
Usage: rescue-usb.sh DEVICE [--yes]

  DEVICE  whole-disk block device, for example /dev/sdc
  --yes   skip the erase confirmation (scripted use); mounted devices and
          ZFS members are still refused
EOF
	exit 2
}

assume_yes=0
device=""
for arg in "$@"; do
	case "$arg" in
	--yes) assume_yes=1 ;;
	-*) usage ;;
	*)
		[ -z "$device" ] || usage
		device="$arg"
		;;
	esac
done
[ -n "$device" ] || usage

if [ ! -b "$device" ]; then
	echo "rescue-usb: $device is not a block device" >&2
	exit 1
fi
device=$(readlink -f "$device")

if [ "$(lsblk -dno TYPE "$device")" != "disk" ]; then
	echo "rescue-usb: $device is not a whole disk; pass the device, not a partition" >&2
	exit 1
fi

# A mounted partition means the stick is still in use; a ZFS member means it
# may belong to a pool. The 4TB backup pool is also a USB disk, so both
# checks are deliberate guards against writing the wrong device.
mounts=$(lsblk -no MOUNTPOINT "$device" | grep -v '^$' || true)
if [ -n "$mounts" ]; then
	echo "rescue-usb: $device has mounted partitions:" >&2
	printf '%s\n' "$mounts" >&2
	exit 1
fi
if lsblk -no FSTYPE "$device" | grep -qx 'zfs_member'; then
	echo "rescue-usb: $device carries a ZFS member (pool disk); refusing" >&2
	exit 1
fi

repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
cd "$repo_root"

echo "Building installer-iso-portable..." >&2
out=$(nix build --no-link --print-out-paths .#installer-iso-portable)
iso=$(find "$out" -maxdepth 2 -type f -name '*.iso' | head -n 1)
if [ -z "$iso" ] || [ ! -f "$iso" ]; then
	echo "rescue-usb: no ISO under $out" >&2
	exit 1
fi
iso_size=$(stat -c %s "$iso")
blockdev=$(command -v blockdev)
dd_cmd=$(command -v dd)
blkid_cmd=$(command -v blkid)
device_size=$(sudo -n "$blockdev" --getsize64 "$device")
if [ "$device_size" -lt "$iso_size" ]; then
	echo "rescue-usb: $device is smaller than the ISO ($device_size < $iso_size)" >&2
	exit 1
fi

echo "Target:" >&2
lsblk -dno NAME,MODEL,SERIAL,SIZE "$device" >&2
echo "Image: $(basename "$iso") ($(numfmt --to=iec "$iso_size"))" >&2

if [ "$assume_yes" -ne 1 ]; then
	printf 'Type YES to erase %s and write the image: ' "$device" >&2
	read -r answer
	if [ "$answer" != "YES" ]; then
		echo "rescue-usb: aborted" >&2
		exit 1
	fi
fi

echo "Writing $iso to $device..." >&2
sudo -n "$dd_cmd" if="$iso" of="$device" bs=4M status=progress conv=fsync
sync

# The kernel may keep the old partition table cached; re-read it before
# verifying the ISO partitions.
sudo -n "$blockdev" --rereadpt "$device" 2>/dev/null || true
sleep 1

label=$(sudo -n "$blkid_cmd" -s LABEL -o value "$device" 2>/dev/null || true)
if [ "$label" != "NIXOS_PORTABLE" ]; then
	echo "rescue-usb: unexpected volume label '$label' (expected NIXOS_PORTABLE)" >&2
	sudo -n "$blkid_cmd" "$device" >&2 || true
	exit 1
fi
if ! lsblk -no FSTYPE "$device" | grep -qx 'vfat'; then
	echo "rescue-usb: no EFI vfat partition on $device" >&2
	lsblk -o NAME,SIZE,FSTYPE,LABEL "$device" >&2
	exit 1
fi

echo "Image verified: NIXOS_PORTABLE with an EFI partition" >&2
lsblk -o NAME,SIZE,FSTYPE,LABEL "$device" >&2

# Refresh the UEFI entry. The device path contains the MBR disk signature and
# partition offset, so a rebuilt ISO can make the previous entry stale.
if [ ! -d /sys/firmware/efi ]; then
	echo "rescue-usb: not booted in UEFI mode; skipping efibootmgr" >&2
	exit 0
fi
# The package has an extra -man output; take the output that carries the
# binary, not both newline-separated store paths.
efi_dir=$(nix build --no-link --print-out-paths nixpkgs#efibootmgr | grep -v -- '-man$' | head -n1)
efibootmgr="$efi_dir/bin/efibootmgr"
if [ ! -x "$efibootmgr" ]; then
	echo "rescue-usb: efibootmgr not found under $efi_dir" >&2
	exit 1
fi
efi_part=$(lsblk -no PARTN,FSTYPE "$device" | awk '$2=="vfat"{print $1; exit}')
if [ -z "$efi_part" ]; then
	echo "rescue-usb: no EFI partition number; skipping efibootmgr" >&2
	exit 0
fi

efi_label='Rescue Portable ISO'
while read -r id; do
	[ -n "$id" ] || continue
	sudo -n "$efibootmgr" -b "$id" -B >/dev/null
	echo "rescue-usb: removed old UEFI entry $id" >&2
done < <(sudo -n "$efibootmgr" | awk -v label="$efi_label" '$0 ~ label {id=$1; gsub(/Boot|\*/,"",id); print id}')

sudo -n "$efibootmgr" -c -d "$device" -p "$efi_part" -L "$efi_label" -l '\EFI\BOOT\BOOTX64.EFI' >/dev/null
new_id=$(sudo -n "$efibootmgr" | awk -v label="$efi_label" '$0 ~ label {id=$1; gsub(/Boot|\*/,"",id); print id; exit}')
if [ -z "$new_id" ]; then
	echo "rescue-usb: could not create the UEFI entry" >&2
	exit 1
fi

# Keep the primary boot entries first. Insert the rescue entry after 000E
# (the NVMe fallback loader) when present, else after 0001, else first; this
# is the firmware fallback slot, not the default boot.
order=$(sudo -n "$efibootmgr" | awk '/^BootOrder:/ {print $2}' | tr ',' '\n' | grep -vx "$new_id" | tr '\n' ',' | sed 's/,$//')
if printf '%s\n' "$order" | grep -qx '000E'; then
	order=$(printf '%s\n' "$order" | awk -v id="$new_id" '{print} $0=="000E"{print id}' | tr '\n' ',' | sed 's/,$//')
elif printf '%s\n' "$order" | grep -qx '0001'; then
	order=$(printf '%s\n' "$order" | awk -v id="$new_id" '{print} $0=="0001"{print id}' | tr '\n' ',' | sed 's/,$//')
elif [ -n "$order" ]; then
	order="$new_id,$order"
else
	order="$new_id"
fi
sudo -n "$efibootmgr" -o "$order" >/dev/null

echo "UEFI entry: $new_id \"$efi_label\" (partition $efi_part)" >&2
sudo -n "$efibootmgr" | grep -E '^BootOrder:|Rescue Portable ISO' >&2
echo "Done. For a one-shot hardware test:" >&2
echo "  sudo $efibootmgr --bootnext $new_id && sudo reboot" >&2
