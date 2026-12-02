# smartctl wrapper for the smartctl exporter.
#
# The exporter discards a device's whole JSON when smartctl reports any message
# at severity "error". The USB-NVMe bridges used for the backup SSDs fail only
# the optional NVMe error-log read ("Read 1 entries from Error Information Log
# failed: scsi error unsupported scsi opcode"), which would drop otherwise
# complete health, wear, spare and temperature data. Strip that single log
# request when the device is addressed through sntasmedia; every other device
# and request passes through unchanged.
{pkgs}:
pkgs.writeShellScript "smartctl-sntasmedia-wrapper" ''
  sntasmedia=0
  for arg in "$@"; do
    if [ "$arg" = "--device=sntasmedia" ]; then
      sntasmedia=1
    fi
  done

  if [ "$sntasmedia" -eq 1 ]; then
    filtered=()
    for arg in "$@"; do
      if [ "$arg" != "--log=error" ]; then
        filtered+=("$arg")
      fi
    done
    exec ${pkgs.smartmontools}/bin/smartctl "''${filtered[@]}"
  fi

  exec ${pkgs.smartmontools}/bin/smartctl "$@"
''
