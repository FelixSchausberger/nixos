# ThinkCentre M920q dual-role host: always-on homelab server whose niri
# session starts on demand when the bedroom projector is hotplugged
# (modules.system.sessionOnDemand). The GUI stack lives in the base closure, so
# no NixOS specialisation switch is involved. AirPlay casting renders into the
# running session over Wayland. Prioritizes low idle power: the compositor only
# runs while a display is connected.
#
# Optimal BIOS (Setup F1) for this NixOS config — not declaratively settable
# via Nix (NVRAM, outside /nix/store); kept here as single source of truth:
#  Startup:  UEFI Only, CSM Disabled, Secure Boot Disabled (systemd-boot unsigned),
#            Boot Priority: NVMe rpool first, USB last, Network Boot Disabled
#  Devices:  SATA AHCI, Serial Port Enabled 3F8/IRQ4 (for console=ttyS0 SOL),
#            Video: Auto, Audio Enabled (projector HDMI + front jack), USB Legacy Enabled
#  Advanced: CPU: VT-x Enabled, VT-d Enabled, TXT Disabled, Hyper-Threading Enabled,
#            C-States Enabled, Turbo Enabled, Above 4G Decoding Disabled
#            Intel Manageability: Enabled, Ctrl-P Enabled, SOL/IDER/KVM Enabled,
#            VT-UTF8 115200n8, Network Static 192.168.178.10/24 gw .1 (ME config, no DHCP), USB Prov Disabled
#  Security: TPM Enabled (if present), SGX Software Controlled / State Disabled + nosgx
#            kernel param (intentional, SGX deprecated, silences "SGX disabled" line),
#            Secure Boot Disabled, Intel TXT Disabled, Computrace Disabled
#  Power:    After Power Loss: Power On, Wake on LAN Enabled (eno1), Deep Sleep Disabled,
#            Automatic Power On Disabled, Enhanced Power Saving Disabled
{
  config,
  inputs,
  lib,
  pkgs,
  ...
}: let
  hostLib = import ../lib.nix;
  hostName = "m920q";
  hostInfo = inputs.self.lib.hosts.${hostName};
  inherit (inputs.self.lib) user;

  # Intel LMS wrapped in an FHS env (Ubuntu deb, see pkgs/intel-lms). The
  # lms.service below runs it natively, so the AMT path needs no container.
  lmsEnv = pkgs.callPackage ../../pkgs/intel-lms {};

  desktopHost = inputs.self.lib.hosts.desktop;
  # The desktop's static address is a /24 (hosts/desktop networkd), so its
  # directed broadcast is the first three octets of the address plus 255.
  desktopBroadcast = "${lib.concatStringsSep "." (lib.init (lib.splitString "." desktopHost.ip))}.255";

  # ntfy runs on this host, so every local alert publisher reaches the homelab
  # topic over loopback.
  homelabAlertsUrl = "http://127.0.0.1:2586/homelab-alerts";

  # MagicDNS name under which Caddy, zellijWeb and opencodeWeb serve.
  tailnetFqdn = "m920q.tailf2f0ca.ts.net";

  ntfySmartNotify = pkgs.writeShellScript "ntfy-smart-notify" ''
    exec ${pkgs.curl}/bin/curl -s -o /dev/null \
      -H "Title: SMART Alert: $SMARTD_DEVICESTRING" \
      -H "Priority: urgent" \
      -H "Tags: warning,cd" \
      -d "$SMARTD_FAILTYPE on $SMARTD_DEVICESTRING: $SMARTD_MESSAGE" \
      ${homelabAlertsUrl}
  '';

  # Desktop power control, invoked over Tailscale SSH from the phone:
  #   ssh m920q desktop-power on|off|status
  # Magic packets are L2 broadcasts and cannot traverse Tailscale
  # (tailscale/tailscale#306), so this runs on the always-on, LAN-connected
  # m920q and replays them as a LAN broadcast; shutdown is a key-based ssh
  # to the desktop. The invoking user's persisted SSH key authenticates the
  # m920q -> desktop hop, and the desktop's user-scoped NOPASSWD rule
  # authorizes poweroff.
  desktopPower = pkgs.writeShellApplication {
    name = "desktop-power";
    runtimeInputs = with pkgs; [wakeonlan iputils openssh curl coreutils];
    text = ''
      host=${desktopHost.ip}
      mac=${desktopHost.lanMac}
      broadcast=${desktopBroadcast}

      up() { ping -c 1 -W 1 "$host" >/dev/null 2>&1; }

      notify() {
        curl -s -o /dev/null -H "Title: $1" -H "Priority: $3" -H "Tags: $4" -d "$2" \
          http://127.0.0.1:2586/desktop-power || true
      }

      case "''${1:-}" in
        on | wake)
          if up; then
            # A finished stream arms `shutdown +15` on the desktop. Opening
            # the Moonlight library starts no stream, so only this cancel
            # keeps the host from powering off under the UI.
            ssh -o BatchMode=yes -o ConnectTimeout=5 desktop \
              sudo -n /run/current-system/sw/bin/shutdown -c >/dev/null 2>&1 || true
            echo "desktop already up"
            exit 0
          fi
          if ! wakeonlan -i "$broadcast" "$mac"; then
            notify "Desktop wake failed" "could not send the magic packet" high warning
            echo "wake packet failed" >&2
            exit 1
          fi
          for _ in $(seq 1 48); do
            if up; then
              notify "Desktop is up" "reachable after wake request" default electric_plug
              echo "desktop up"
              exit 0
            fi
            sleep 5
          done
          notify "Desktop did not wake" "still unreachable after 240s" high warning
          echo "desktop did not wake" >&2
          exit 1
          ;;
        off | shutdown)
          if ! up; then echo "desktop already off"; exit 0; fi
          if ! ssh -o BatchMode=yes -o ConnectTimeout=5 desktop sudo -n /run/current-system/sw/bin/poweroff; then
            notify "Desktop shutdown failed" "poweroff over SSH failed" high warning
            echo "poweroff over ssh failed" >&2
            exit 1
          fi
          for _ in $(seq 1 30); do
            if ! up; then
              notify "Desktop is off" "powered down after request" default crescent_moon
              echo "desktop off"
              exit 0
            fi
            sleep 3
          done
          notify "Desktop still on" "poweroff accepted but host stayed reachable" high warning
          echo "desktop still reachable after poweroff" >&2
          exit 1
          ;;
        status)
          if up; then echo up; else echo down; fi
          ;;
        *)
          echo "usage: desktop-power on|off|status" >&2
          exit 2
          ;;
      esac
    '';
  };
in {
  imports =
    [
      ./disko.nix
      ../shared-tui.nix
      ../boot-zfs.nix
      ../../modules/system/boot-fallback.nix
      ../../modules/system/homelab
      ../../modules/system/tailscale.nix
      ../../modules/system/backup.nix
      ../../modules/system/hardware/power-management.nix
      ../../modules/system/media-client.nix
      ../../modules/system/media-kiosk
      ../../modules/system/airplay-receiver.nix
      inputs.stylix.nixosModules.stylix
      ../../modules/system/stylix-catppuccin.nix
      ../../modules/system/nixpkgs-overlays.nix
      ../../modules/vitals.nix
    ]
    ++ hostLib.wmModules hostInfo.wms;
  hostConfig = {
    inherit hostName;
    inherit (hostInfo) isGui wms;
    performanceProfile = "server-efficiency";

    zellijAutoAttach.sessionName = "homelab";

    # The GUI stack is part of the base closure (niri via hostInfo.wms), but the
    # session starts on projector hotplug through modules.system.sessionOnDemand
    # rather than a display manager at boot.
    autoStartSession = false;
  };

  # Single-compositor guarantee: the on-demand session starts niri.service
  # itself, so UWSM must not also manage a Wayland session.
  programs.uwsm.enable = lib.mkForce false;

  modules.system.sessionOnDemand.enable = true;

  # Firmware updates are a hardware concern independent of the session.
  modules.system.firmware.enable = true;

  services.vitals = {
    enable = true;
    headless = true;
  };

  # The tracker scan needs the node exporter textfile collector that this
  # host's monitoring stack already runs; it feeds the homepage Nix band.
  services.nixpkgsVulnerabilityScan.enable = true;

  environment.systemPackages = with pkgs;
    [
      wakeonlan # Send magic packets to wake desktop from homelab
      desktopPower # Wake/shut down the desktop over Tailscale SSH from the phone
      powertop # CPU C-state residency, wakeups/sec, power estimation
      iotop # Per-process disk IO monitoring
      htop # Process monitoring (already included via btop but useful)
      lm_sensors # Temperature, voltage, fan speed via hwmon
      immich-go # Bulk import tool for Immich
    ]
    ++ [
      inputs.iris.packages.${pkgs.stdenv.hostPlatform.system}.iris
    ];

  # Mosh for roaming interactive sessions; survives network changes and
  # suspend. mosh-server picks its UDP port by scanning 60001-60999 upward
  # (mosh's Network::PORT_RANGE_LOW/HIGH), so the firewall has to cover that
  # whole scan space: the previous hand-written 60000-60010 window admitted
  # only the first ten allocations, so a direct-LAN client that landed on a
  # higher port had its UDP dropped and mosh timed out while ssh kept
  # working. openFirewall opens nixpkgs' 60000-61000 range for this; the
  # tailnet path never depended on it because tailscale0 is trusted.
  programs.mosh = {
    enable = true;
    openFirewall = true;
  };

  boot.kernelParams = lib.mkAfter [
    # 6 GiB on a 16 GiB host: steady ARC residency is ~4 GiB, and the
    # headroom above it must absorb Immich ML bursts without pushing
    # immich/HA/jellyfin into swap (observed 2026-10 with an 8 GiB cap).
    "zfs.zfs_arc_max=6442450944"
    "zfs.zfs_arc_min=536870912"
    # Do NOT add "console=ttyS0,115200n8" here. The ttyS0 UART on this board
    # is the ME/AMT virtual serial (PCI 00:16.3), not the physical COM port,
    # and registering it as a kernel console hangs the boot silently right
    # after the EFI stub (no console ever registers; Sep 2026: every bootable
    # generation lacks it, five hanging generations across 6.18.48/6.12.107
    # all had it, menu-editor removal test boots). Post-boot SOL login still
    # works via serial-getty@ttyS0 below once AMT has an IP.
    # SGX is deprecated/unused on this headless homelab and the BIOS leaves it
    # disabled. Suppress the informational "x86/cpu: SGX disabled by BIOS"
    # message that otherwise appears as the last log line before boot stalls on
    # an unrelated failure, which misleads diagnosis.
    "nosgx"
    # Hide informational spam (ACPI AE_ALREADY_EXISTS flood, ~56 lines) so a
    # real hang point is visible on console/SOL photos. Errors still journaled.
    "loglevel=3"
    # Crash forensics: stream kernel printk to the desktop over UDP
    # netconsole. console=ttyS0 cannot serve as a kernel console here (the
    # ME/AMT UART hangs early boot, see above), so netconsole is this box's
    # only kernel-console path. It transmits from printk context via
    # netpoll, which keeps working after userspace and disk I/O are gone -
    # exactly the window a panic, soft lockup, or missed watchdog pet leaves
    # before the iTCO_wdt hard-reset wipes the evidence (two unlogged deaths
    # in Oct 2026, empty pstore after each). The destination MAC is pinned in
    # the param because no ARP can run at panic time. Best effort by nature:
    # the receiver lives on the desktop, which is not always on; a death
    # while it is off still surfaces through the unclean-shutdown alert,
    # just without a kernel trace. Streams err-level and above
    # (loglevel=3 above); a reboot applies the param.
    "netconsole=6666@${hostInfo.ip}/eno1,6666@${desktopHost.ip}/${desktopHost.lanMac}"
    # Crash forensics floor: a 4 MiB e820-reserved DRAM region for
    # pstore/ramoops. netconsole (above) only delivers printk while the
    # desktop receiver is up; the ramoops region catches the dmesg dump of
    # any panic or oops regardless of the receiver, survives the warm reset
    # (panic=30, watchdog) that follows, and is read back from
    # /sys/fs/pstore on the next boot, where the already-enabled
    # systemd-pstore.service archives it into the persisted
    # /var/lib/systemd/pstore (below) and clears the zone for the next
    # event. The address sits mid-range inside the firmware-stable System
    # RAM window 0x100000000-0x4bc7fffff (verified identical e820 across
    # boots): the loader places the kernel image (KASLR) and the initrd
    # below 4 GiB, and the memmap reservation excludes the region from
    # every kernel allocation. record_size is the kmsg zone size for the
    # module (the DT binding's dmesg-size has no such module param); the
    # other zone sizes default to 4 KiB each and are zeroed explicitly, so
    # the whole region is four 1 MiB panic-record slots (a 4-deep ring).
    # The nixpkgs kernel ships PSTORE_RAM=m but no PSTORE_CONSOLE, so this
    # records panic/oops dmesg dumps, not a continuously updated console
    # log - a hard watchdog reset without a panic still leaves no trace
    # here (netconsole or the unclean-shutdown alert cover that case).
    # Cold power loss clears the region as well; a reboot applies the
    # params.
    "pstore.backend=ramoops"
    "memmap=4M$0x180000000"
    "ramoops.mem_address=0x180000000"
    "ramoops.mem_size=0x400000"
    "ramoops.record_size=0x100000"
    "ramoops.console_size=0"
    "ramoops.ftrace_size=0"
    "ramoops.pmsg_size=0"
    "ramoops.dump_oops=1"
    "ramoops.ecc=1"
  ];

  # Loaded after network-online rather than via boot.kernelModules: the NIC
  # spends over two minutes negotiating carrier at cold boot, so an early
  # load would fail to bind eno1 and stay dead for the whole boot. The
  # netconsole= param above applies when the module finally loads.
  systemd.services.netconsole-load = {
    description = "Load netconsole for kernel printk streaming to the desktop";
    after = ["network-online.target"];
    wants = ["network-online.target"];
    wantedBy = ["multi-user.target"];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = "${pkgs.kmod}/bin/modprobe netconsole";
    };
  };

  # A getty on the AMT serial console: recover a text login via Serial-over-LAN
  # with no monitor attached. Works independently of the GUI/tty1 config.
  systemd.services."serial-getty@ttyS0" = {
    enable = true;
    wantedBy = ["getty.target"];
    unitConfig.After = ["dev-ttyS0.device"];
  };

  # Unattended hang recovery (hardware watchdog, lockup-to-panic, emergency
  # deadman) is configured under modules.system.watchdog below. It covers
  # runtime hangs only; early-boot hangs (systemd not yet running) still need
  # AMT or the console.

  nixpkgs.hostPlatform = lib.mkDefault "x86_64-linux";

  # Follow the 6.18 line (currently 6.18.48, also the nixpkgs default again
  # since the #142 lock refresh). History: #133 pinned LTS 6.12 because 6.18.48
  # appeared to hang before journald (5 failed boots), but the hangs were later
  # traced to the ME/AMT console=ttyS0 UART (see kernelParams above; removal
  # test boots), not the kernel — so 6.18.48 gets a retest instead of a fresh
  # unpin. The explicit pin (not the floating default) holds this line if
  # upstream flips the default again. If a 6.18 boot hangs, boot the previous
  # generation from the systemd-boot menu; boot-fallback-cleanup removes only
  # proven-exhausted entries. The ZFS module rebuild follows the pinned kernel
  # via the hosts/boot-zfs.nix override. No new flake input:
  # linuxPackages_6_18 ships in the existing nixpkgs pin (cached).
  boot.kernelPackages = lib.mkForce pkgs.linuxPackages_6_18;

  services.xserver.videoDrivers = lib.mkDefault [
    "modesetting"
    "intel"
  ];

  networking.hostId = lib.mkForce "b580701b";

  # Wired-only server; no Wi-Fi device is installed (the M.2 slot is empty).
  # iwd otherwise runs a station-mode daemon that can never find a device.
  networking.wireless.iwd.enable = lib.mkForce false;

  networking.useNetworkd = true;
  networking.networkmanager.enable = lib.mkForce false;

  systemd.network = {
    enable = true;
    networks = {
      "10-eno1" = {
        matchConfig.Name = "eno1";
        # Fritz!Box LAN side runs at MTU 1492 (mirrors its PPPoE WAN MTU).
        # Keep the client at 1492 so full-size IPv6 packets aren't dropped
        # before ICMPv6 PMTUD can adapt (measured: payload 1452 = 1500 total fails
        # even to the router; 1444 = 1492 works).
        linkConfig = {
          MTUBytes = "1492";
          RequiredForOnline = "routable";
        };
        networkConfig.DHCP = "no";
        address = ["192.168.178.2/24"];
        gateway = ["192.168.178.1"];
        domains = ["local"];
        # The ME never receives frames this host transmits (it sits behind
        # the same NIC port and only answers inbound probes from other
        # ports), so neighborless lookups for .10 burn an ARP timeout and
        # then log an ICMP unreachable. Pin the ME MAC (shared with eno1);
        # host-to-AMT traffic goes through the DNAT relay below, never over
        # the wire.
        neighbors = [
          {
            Address = "192.168.178.10";
            LinkLayerAddress = "e8:6a:64:9f:a0:50";
          }
        ];
      };
    };
    wait-online = {
      extraArgs = ["--interface=eno1"];
      # The onboard NIC can spend over two minutes negotiating carrier at a
      # cold boot. The 120s default then times out, and because a failed
      # systemd-networkd-wait-online does not block network-online.target, that
      # target still fires while the LAN is down and its consumers
      # (fritz-exporter, alertmanager, nextcloud, vaultwarden) start against a
      # dead network. Hold the gate until the link is actually routable.
      timeout = 300;
    };
  };

  # AMT remote path. The NIC's ME filter steals dst-.10 TCP/16992 frames
  # before host RX (tcpdump and amt_guard never see them), and the ME never
  # receives frames this host transmits, so host- and tailnet-originated
  # WS-Man/HTTP is DNAT'd to the relay below, where a host socat
  # re-originates the connection from loopback - LMS only serves loopback
  # peers (PortForwardingService _isLocal), which no on-wire or routed
  # client can satisfy. ICMP and foreign ports do reach the host and are
  # dropped by amt_guard instead of being forwarded into a dead end.
  # flushRuleset stays at its false default: only the amtfix table is
  # replaced on reload, leaving the firewall table alone.
  networking.nftables = {
    enable = true;
    tables.amtfix = {
      family = "inet";
      content = ''
        chain amt_guard {
          type filter hook forward priority filter - 10; policy accept;
          iifname "eno1" ip daddr 192.168.178.10 counter drop
        }

        chain amt_dnat {
          type nat hook prerouting priority dstnat; policy accept;
          iifname "tailscale0" ip daddr 192.168.178.10 tcp dport 16992 dnat ip to 192.168.178.2:26992
        }

        chain amt_dnat_out {
          type nat hook output priority dstnat; policy accept;
          ip daddr 192.168.178.10 tcp dport 16992 dnat ip to 192.168.178.2:26992
        }
      '';
    };
  };

  # LMS and the relay are deliberately not started at boot (the AMT path is
  # only needed when something actually reaches for it); the converge timer
  # below pulls both units up shortly after boot and keeps them healed.
  systemd.services.lms = {
    description = "Intel Local Manageability Service (AMT loopback proxy)";
    serviceConfig = {
      Restart = "on-failure";
      RestartSec = "10s";
      ExecStart = "${lmsEnv}/bin/intel-lms";
    };
  };

  # Client-facing side of the AMT path: amt_dnat/amt_dnat_out send tailnet
  # and host-originated .10:16992 SYNs here, and socat re-originates each
  # connection from loopback so LMS sees a local peer. Bound to the host's
  # own address instead of 0.0.0.0: LMS already owns 127.0.0.1:16992 and a
  # wildcard bind would collide with it (specific-address binds do not).
  systemd.services.amt-relay = {
    description = "AMT relay (loopback re-origination for DNAT'd clients)";
    after = ["lms.service"];
    requires = ["lms.service"];
    serviceConfig = {
      Restart = "on-failure";
      RestartSec = "10s";
      ExecStart = "${pkgs.socat}/bin/socat TCP-LISTEN:26992,bind=192.168.178.2,reuseaddr,fork TCP:127.0.0.1:16992";
    };
  };

  systemd.services.amt-relay-converge = {
    description = "Converge the AMT relay stack (LMS + socat)";
    serviceConfig.Type = "oneshot";
    script = ''
      set -eu
      # Nothing in this stack is wanted by boot targets, so this timer is its
      # only activator: bring both units up (idempotent starts) and verify the
      # full host path end to end.
      systemctl start lms.service
      systemctl start amt-relay.service
      # End-to-end health through the host output DNAT: a relay whose LMS
      # died underneath it still listens (and reports active) while every
      # probe fails, so a failure restarts the chain instead of only the
      # listener. Requires= propagation stops the relay together with lms.
      if ! ${pkgs.curl}/bin/curl -fsS --max-time 3 -o /dev/null http://192.168.178.10:16992/; then
        echo "amt path probe failed, restarting lms + amt-relay" >&2
        systemctl restart lms.service
        systemctl start amt-relay.service
      fi
    '';
  };

  systemd.timers.amt-relay-converge = {
    wantedBy = ["timers.target"];
    timerConfig = {
      OnBootSec = "1min";
      OnUnitActiveSec = "2min";
      AccuracySec = "5s";
    };
  };

  # Two findings in the high bucket have no fixed build in nixos-unstable:
  # glibc 2.44-57 (CVE-2026-84243) and nmap 7.991 (NIXPKGS-2026-3680, five
  # parser CVEs; the tool only reads hostile input when run by hand). Keep
  # critical CVEs paging while muting the high-severity bucket that holds
  # them; the service recreates the silence after an Alertmanager restart and
  # stops doing so at the fixed expiry. That expiry is the review date for
  # both: whoever renews it checks each package has moved instead of dropping
  # the silence once glibc is patched and paging for nmap instead.
  systemd.services.alertmanager-cve-silence = {
    description = "Time-boxed silence for the unfixable high CVEs";
    after = ["alertmanager.service"];
    wants = ["alertmanager.service"];
    wantedBy = ["multi-user.target"];
    path = [
      pkgs.coreutils
      pkgs.curl
      pkgs.jq
    ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      TimeoutStartSec = "120s";
    };
    script = ''
      set -eu
      end="2026-12-09T00:00:00Z"
      if [ "$(date -u +%s)" -ge "$(date -u -d "$end" +%s)" ]; then
        exit 0
      fi

      for _ in $(seq 1 30); do
        if curl -fsS -o /dev/null http://127.0.0.1:9093/-/ready; then
          break
        fi
        sleep 1
      done

      if curl -fsS http://127.0.0.1:9093/api/v2/silences \
        | jq -e '.[] | select(.status.state == "active") | .matchers[] | select(.name == "alertname" and .value == "NixpkgsVulnerability")' \
        >/dev/null; then
        exit 0
      fi

      starts=$(date -u +%Y-%m-%dT%H:%M:%SZ)
      payload=$(jq -n \
        --arg starts "$starts" \
        --arg ends "$end" \
        --arg comment "glibc CVE-2026-84243 and nmap NIXPKGS-2026-3680 have no fix in nixos-unstable as of 2026-12-01; review by $end" \
        '{
          matchers: [
            {name: "alertname", value: "NixpkgsVulnerability", isRegex: false, isEqual: true},
            {name: "severity", value: "high", isRegex: false, isEqual: true}
          ],
          startsAt: $starts,
          endsAt: $ends,
          createdBy: "m920q-cve-silence",
          comment: $comment
        }')
      curl -fsS -X POST -H 'Content-Type: application/json' \
        --data "$payload" http://127.0.0.1:9093/api/v2/silences >/dev/null
    '';
  };

  # Network daemons must not be restarted mid-deploy: networkd owns the LAN link
  # (static IP, MTU), resolved handles DNS, tailscaled the tailnet, and AdGuard
  # is the LAN DNS server. switch-to-configuration otherwise restarts any unit
  # whose file changed, which can drop the SSH/deploy connection. The restarts
  # are deferred to the nightly maintenance window (maintenance.deferredRestarts).
  systemd.services.systemd-networkd.restartIfChanged = lib.mkForce false;
  systemd.services.systemd-resolved.restartIfChanged = lib.mkForce false;
  systemd.services.tailscaled.restartIfChanged = lib.mkForce false;
  systemd.services.adguardhome.restartIfChanged = lib.mkForce false;

  # The network-maintenance sanity gate pre-checks that these still exist in the
  # rendered network config; fail loudly if someone removes them.
  assertions = [
    {
      assertion = builtins.elem "192.168.178.2/24" (config.systemd.network.networks."10-eno1".address or []);
      message = "m920q: 10-eno1 must keep static address 192.168.178.2/24 (network-maintenance sanity gate depends on it)";
    }
    {
      assertion = builtins.elem "192.168.178.1" (config.systemd.network.networks."10-eno1".gateway or []);
      message = "m920q: 10-eno1 must keep gateway 192.168.178.1 (network-maintenance sanity gate depends on it)";
    }
    {
      # Production runs the AirPlay receiver in gui mode; nothing in the VM
      # tests exercises that layer (tests-vm runs headless), so pin the
      # niri-session.target bindings at eval time.
      assertion = let
        ux = config.systemd.user.services.uxplay or null;
      in
        ux
        != null
        && builtins.elem "niri-session.target" (ux.after or [])
        && builtins.elem "niri-session.target" (ux.wantedBy or []);
      message = "m920q: uxplay gui service must stay bound to niri-session.target (wayland socket availability)";
    }
    {
      # Bedroom deployment: nothing scheduled may wake the disks between
      # 00:00 and 09:00. smartd slots are (S/../.././HH) per man 5 smartd.conf;
      # the rendered self-test schedule must not start inside that window.
      assertion =
        builtins.match
        ".*(S/../../\\./0[0-8]|L/../../\\./0[0-8]).*"
        config.services.smartd.defaults.autodetected
        == null;
      message = "smartd schedule must not fire inside the 00:00-09:00 quiet window";
    }
  ];

  # ramoops must be loaded when a panic hits for the death to leave a trace
  # in the reserved region (see kernelParams above); vkms is unrelated.
  boot.kernelModules = ["vkms" "ramoops"];

  # KillMode "mixed": SIGTERM to the daemon, SIGKILL to the rest of its cgroup.
  # A nix-daemon restart during switch-to-configuration otherwise waits on the
  # daemon's worker processes to exit, which can stall a rebuild; mixed bounds
  # that wait while still tearing the whole cgroup down.
  systemd.services.nix-daemon.serviceConfig.KillMode = lib.mkForce "mixed";

  systemd.sockets.nix-daemon.enable = false;
  systemd.sockets.determinate-nixd.enable = false;

  systemd.units."home-${user}-.cache-zellij.mount" = {
    overrideStrategy = lib.mkForce "asDropin";
    text = lib.mkForce ''
      [Mount]
      LazyUnmount=yes
    '';
  };

  fileSystems."/per".neededForBoot = true;
  fileSystems."/home".neededForBoot = true;

  # Shutdown-time stamp storage for the maintenance module's unclean-shutdown
  # detector (modules.system.maintenance.monitoring.detectUncleanShutdown).
  # Declared here, not in the module, because the impermanence module is not
  # loaded in VM-test machines that import maintenance.nix, where the
  # environment.persistence option does not exist.
  environment.persistence."/per".directories = [
    "/var/lib/crash-detect"
    # systemd-pstore moves the panic/oops records out of /sys/fs/pstore
    # (the ramoops region, see kernelParams above) here at every boot; the
    # region is one event deep, so without this archive a second death
    # overwrites the first one's evidence.
    "/var/lib/systemd/pstore"
  ];

  services = {
    geoclue2.enable = lib.mkForce false;

    dbus.implementation = lib.mkForce "dbus";

    # The on-demand projector session has no PAM password, so the login keyring
    # cannot be unlocked. A Secret Service request instead leaves a gcr password
    # dialog on the projector, hidden behind a fullscreen cast until it ends.
    # Nothing on this host stores secrets there (gh uses hosts.yml, unattended
    # jobs read sops files), and the niri NixOS module enables the daemon by
    # default, so turn it off here. mkForce because that module sets it too.
    gnome.gnome-keyring.enable = lib.mkForce false;

    journald = {
      settings.Journal = {
        RateLimitIntervalSec = "30s";
        RateLimitBurst = 100;
        SystemMaxUse = "500M";
        SystemMaxFileSize = "50M";
        Compress = "yes";
        ForwardToSyslog = "no";
      };
    };
  };

  # Keychron K6 HE raw HID (VID 0x3434) for VIA and Keychron Launcher; the
  # STM32 DFU rules (0483:df11) come from the base QMK rules.
  hardware.keyboard.qmk = {
    enable = true;
    keychronSupport = true;
  };

  # Bluetooth serves the JBL Flip 6 audio sink (projector kiosk and general
  # music playback) and a BT Steam Controller if one is used. The USB CSR8510
  # dongle is attached (controller 00:0A:CD:34:9D:7A); the optional M.2
  # WLAN/BT card is not installed. The JBL link key lives under
  # /var/lib/bluetooth, which is on the persistent /per dataset, so the bond
  # survives reboots. Experimental exposes device battery; KernelExperimental
  # enables ISO sockets for recent controllers.
  hardware.bluetooth = {
    enable = true;
    powerOnBoot = true;
    settings.General = {
      ControllerMode = "dual";
      Experimental = true;
      KernelExperimental = true;
    };
  };

  # The CSR8510 dongle parks in USB autosuspend after two seconds; keep it
  # powered so classic page and connection attempts do not race the resume
  # path. It is the host's only Bluetooth radio.
  services.udev.extraRules = ''
    ACTION=="add", SUBSYSTEM=="usb", ATTR{idVendor}=="0a12", ATTR{idProduct}=="0001", TEST=="power/control", ATTR{power/control}="on"
  '';

  # powertop --auto-tune runs after the udev add rule and resets the CSR8510
  # to autosuspend; re-assert on after the tuning run so the first classic
  # page after boot does not race the resume path.
  systemd.services.bluetooth-dongle-power = {
    description = "Keep the CSR8510 Bluetooth dongle out of USB autosuspend";
    wantedBy = ["multi-user.target"];
    after = ["powertop.service"];
    serviceConfig = {
      Type = "oneshot";
      ExecStart = pkgs.writeShellScript "bluetooth-dongle-power" ''
        for d in /sys/bus/usb/devices/*; do
          [ "$(cat "$d/idVendor" 2>/dev/null)" = "0a12" ] || continue
          [ "$(cat "$d/idProduct" 2>/dev/null)" = "0001" ] || continue
          echo on > "$d/power/control"
        done
      '';
    };
  };

  # Headless-first host: no login prompt on tty1 (it would leak hostname and
  # username to the projector room, and the on-demand compositor uses the DRM
  # seat directly). Emergency shells (sulogin via rescue/emergency) and SSH are
  # unaffected. Suppress the getty template: systemd-getty-generator adds
  # getty@tty1 to getty.target at every boot regardless of enablement, and
  # this host needs no VT at all. serial-getty@ttyS0 uses a different template
  # and stays available for AMT SOL. The kiosk uses seatd/DRM, not a VT, so
  # this does not affect it.
  systemd.suppressedSystemUnits = ["getty@.service"];

  # Root ownership signals tmpfiles that subdirectory ownership transitions are intentional
  systemd.tmpfiles.rules = [
    "d /per/mnt/data/media 0755 root root -"
  ];

  hardware.profiles.powerManagement = {
    enable = true;
    lanInterface = "eno1";
    lanMacAddress = "e8:6a:64:9f:a0:50";
    suppressLeds = true;
    # thermald >= 2.5.12 refuses to start on non-mobile ACPI platform profiles
    # (upstream intel/thermal_daemon#562); kernel TCC throttling and RAPL limits
    # provide thermal protection on this desktop.
    intelCpuThermals = false;
  };

  systemd.timers.zfs-snapshot-frequent.enable = lib.mkForce false;

  # Logical database dumps. The databases live under /var/lib/postgresql on
  # rpool/eyd/root, which no snapshot policy covers, so until this ran they had
  # no copy at all. The dumps land on the per dataset: sanoid snapshots it and
  # the bpool replication carries it off the NVMe. The module rotates the
  # current and previous dump; there is no retention knob to configure.
  services.postgresqlBackup = {
    enable = true;
    databases = ["immich" "nextcloud"];
    location = "/per/var/backup/postgresql";
    compression = "zstd";
    # Awake window: the host keeps the chassis blower on its slowest curve
    # between 00:00 and 09:00 (see nightQuiet below), and the module default
    # of 01:15 lands a zstd run inside it.
    startAt = "*-*-* 13:40:00";
  };

  services.smartd = {
    enable = true;
    # Self-tests run in the awake window (14:00), not at night: a short test
    # on a 2.5" HDD is ~30 min of constant seeking, audible in the bedroom
    # (observed 02:18-02:48, 2026-09-16). Quiet window is 00:00-09:00; the
    # assertions entry keeps any future schedule edit inside it.
    defaults.autodetected = "-a -s (S/../.././14|L/../../7/14) -m <nomailer> -M exec ${ntfySmartNotify}";
    notifications.wall.enable = false;
    notifications.mail.enable = false;
  };

  modules.system.mediaClient.enable = true;

  # Controller-first kiosk inside the on-demand niri session. desktopPower is
  # passed in so the Moonlight tile reuses the host's WoL + ping + ntfy path.
  # The page paints the selector-published wallpaper, the same file Homepage
  # uses, with the packaged default as the fallback while the pool is absent.
  modules.system.mediaKiosk = {
    enable = true;
    inherit desktopPower;
    wallpaperFile = "${inputs.self.lib.wallpapers.root}/${inputs.self.lib.wallpapers.current}";
  };

  # Bedroom quiet window (00:00-09:00): EPP drop + no turbo keeps the single
  # chassis blower on its slowest curve overnight. Timers below move every
  # non-by-the-second job cluster into the awake window; the same rule used
  # for smartd self-tests (14:00) applies here.
  modules.system.nightQuiet.enable = true;
  systemd.timers."zfs-snapshot-weekly".timerConfig.OnCalendar = lib.mkForce "Sun 13:15:00";
  systemd.timers."zfs-snapshot-monthly".timerConfig.OnCalendar = lib.mkForce "Sun *-*-01..07 13:15:00";
  systemd.timers."zpool-trim".timerConfig.OnCalendar = lib.mkForce "Sun 13:20:00";
  systemd.timers.fstrim.timerConfig.OnCalendar = lib.mkForce "Sun 13:25:00";
  systemd.timers."nextcloud-cleanup".timerConfig.OnCalendar = lib.mkForce "Sun 13:30:00";
  # Phone-originated vault edits arrive through the Syncthing P2P share
  # (modules/system/homelab/syncthing-vault.nix) as direct server-side writes,
  # which are invisible to the Nextcloud external-storage file cache
  # until the scan refreshes it; the 1h module default would hold desktop
  # clients a stale vault for up to an hour after every phone save.
  systemd.timers."nextcloud-scan-external".timerConfig.OnUnitActiveSec = lib.mkForce "5min";

  # AirPlay receiver renders into the on-demand niri session (waylandsink), so a
  # MacBook mirror appears as a fullscreen window over the desktop and
  # disappears when mirroring stops. It starts and stops with the session
  # (niri-session.target), which only runs while a display is connected.
  modules.system.airplayReceiver = {
    enable = true;
    mode = "gui";
    # The MacBook's AirPlay client reports its own uptime in the audio
    # timestamps (journal 2026-11-18: ntp_time 1795018220 against a pipeline
    # base_time of 1795036918, a 5 h 12 min gap). With timestamp sync enabled
    # the first mirror after the client has been idle stalls on its first
    # frame and only a reconnect recovers it. -vsync no is UxPlay's
    # documented mode for a Mac second monitor; it does not drop late frames.
    timestampSync = false;
  };

  hardware.steam-hardware.enable = true;

  # udev autoloads the BIOS OC watchdog (P2SB sideband) alongside the
  # initrd-forced iTCO_wdt, and whichever registers first wins /dev/watchdog0 —
  # systemd was petting intel_oc_wdt while iTCO_wdt sat unpetted on watchdog1.
  # Blacklist it so the standard PCH TCO timer deterministically owns
  # /dev/watchdog0. Needs a reboot to take effect.
  boot.blacklistedKernelModules = ["intel_oc_wdt"];

  # Out-of-band alert channel: the topic name is password-equivalent and
  # the repo is public, so the secondary ntfy URL lives in a sops secret.
  sops.secrets."ntfy/secondary-url" = {};

  # Tailscale auth key for tailscaled-autoconnect's automated re-login.
  sops.secrets."tailscale/auth-key" = {};

  # Cloudflare DNS API token for the ACME DNS-01 challenge that issues the
  # wildcard certificate for schausberger.dev. The token needs Zone:DNS:Edit
  # on that zone only; lego receives it as an environment variable.
  sops.secrets."acme/cloudflare-dns-token" = {};
  sops.templates."acme-cloudflare-env" = {
    content = "CLOUDFLARE_DNS_API_TOKEN=${config.sops.placeholder."acme/cloudflare-dns-token"}";
    owner = "root";
    mode = "0400";
  };

  modules.system = {
    # Unattended hang recovery. The hardware watchdog resets a wedged kernel;
    # detectable lockups become panics that reboot (panic=30); and if systemd
    # lands in emergency/rescue the deadman auto-reboots after a grace period
    # so systemd-boot boot counting rolls back to a working generation instead
    # of idling locked out of SSH/Tailscale/network. A human at the console can
    # cancel the deadman with: systemctl stop emergency-deadman.
    # iTCO_wdt is the watchdog device on this Intel chipset.
    watchdog = {
      enable = true;
      watchdogKernelModules = ["iTCO_wdt"];
    };

    stylix-catppuccin.enable = true;
    # Bless-driven cleanup: generations whose boot entries exhausted their
    # tries are deleted once enough good generations exist (see module).
    bootFallback.enable = true;
    # Pull-based GitOps: converge to main automatically. m920q hosts the ntfy
    # endpoint itself, so alerts go through the loopback address.
    comin = {
      enable = true;
      alertNtfyUrl = homelabAlertsUrl;
      # Development host: poll the local checkout so jjtest deploys
      # testing-m920q with switch-to-configuration test (no bootloader change)
      # seconds after the bookmark moves, without a GitHub round trip.
      localRemote.enable = true;
    };
    maintenance = {
      enable = true;
      monitoring = {
        enable = true;
        alerts = true;
        # Crash forensics: pages when a boot ended without reaching
        # shutdown.target. The box has died unlogged before (Sep/Oct 2026:
        # wtmp "crash" marks, empty pstore after every death), and the
        # watchdog/deadman recovery resets hide the cause by design - this
        # makes the death at least countable.
        detectUncleanShutdown = true;
        # Out-of-band safety net: an external ntfy topic (in a secret, the
        # topic name is password-equivalent) that receives a health alert
        # only when publishing to the local topic fails, because ntfy state
        # lives on this pool and a full pool kills it exactly when disk
        # alerts matter most.
        secondaryNtfyUrlFile = config.sops.secrets."ntfy/secondary-url".path;
      };
      # Network daemon restarts are deferred to a nightly window (04:00) so
      # daytime deploys never drop the link; see restartIfChanged = false above.
      deferredRestarts = {
        enable = true;
        services = [
          "systemd-networkd"
          "systemd-resolved"
          "tailscaled"
          "adguardhome"
        ];
        networkSanity = {
          interface = "eno1";
          address = "192.168.178.2/24";
          gateway = "192.168.178.1";
        };
        # Reboots are opt-in: a kernel update only takes effect after a reboot,
        # but that must not destroy the long-lived homelab Zellij session. The
        # maintenance module already sends an ntfy "Reboot Pending" alert when a
        # kernel is deployed-but-not-booted, so reboot manually when convenient.
        # (Also guards the 6.18.48 hang: no nightly auto-reboot into a
        # hanging entry while boot entries are untrusted.)
        autoRebootForKernel = false;
      };
      # m920q hosts the ntfy endpoint and is always on, so it watches the
      # lock-refresh CI for every host; interactive `update` failures are
      # visible on the invoking host already.
      lockRefreshWatch.enable = true;
    };
  };

  boot.zfs.extraPools = [
    "dpool"
    "bpool"
  ];

  # Non-critical pools must never drag the whole system into emergency mode.
  # A failing mount of dpool/data or bpool/backup (e.g. USB backup drive not
  # present at boot) previously failed local-fs.target, which dropped systemd
  # into emergency and locked out SSH/Tailscale/network entirely. Automount (+
  # noauto) makes these lazy: they mount on first access instead of at boot,
  # so a failure becomes a per-open error rather than a system-wide event.
  fileSystems = {
    "/per/mnt/data" = {
      device = "dpool/data";
      fsType = "zfs";
      neededForBoot = false;
      options = ["noauto" "x-systemd.automount"];
    };
    "/per/mnt/backup" = {
      device = "bpool/backup";
      fsType = "zfs";
      neededForBoot = false;
      options = ["noauto" "x-systemd.automount"];
    };
  };

  # Service data predates the services/ domain split. The move ships with the
  # dataPath changes in the same commit: nixpkgs' nextcloud setup runs
  # maintenance:install when config.php is missing (against the existing
  # non-empty DB -> failure -> restart loop), and comin switches automatically
  # on merge, so the move can only happen inside activation, before units
  # restart. /per/mnt/data is automounted: the condition tests trigger the
  # mount, and an absent pool makes them false, so this no-ops when dpool is
  # unavailable. A pre-existing target aborts nothing - the old dir stays put
  # for manual reconciliation rather than a blind merge.
  system.activationScripts.migrateServiceData = ''
    if [ -d /per/mnt/data/nextcloud ] && [ ! -e /per/mnt/data/services/nextcloud ]; then
      mkdir -p /per/mnt/data/services
      mv /per/mnt/data/nextcloud /per/mnt/data/services/nextcloud
    fi
    if [ -d /per/mnt/data/immich ] && [ ! -e /per/mnt/data/services/immich ]; then
      mkdir -p /per/mnt/data/services
      mv /per/mnt/data/immich /per/mnt/data/services/immich
    fi
  '';

  modules.system.homelab = {
    adguardhome = {
      enable = true;
      # The homelab hostnames are served privately: this resolver answers
      # them with the node's tailnet address, so only tailnet clients can
      # reach them and the public zone needs no A records for services. The
      # apex and mail records stay untouched; the list is explicit so a
      # future public hostname (the CV page) is not swallowed by a wildcard.
      rewrites = {
        "photos.schausberger.dev" = "100.105.37.12";
        "music.schausberger.dev" = "100.105.37.12";
        "grafana.schausberger.dev" = "100.105.37.12";
        "adguard.schausberger.dev" = "100.105.37.12";
        "cloud.schausberger.dev" = "100.105.37.12";
        "books.schausberger.dev" = "100.105.37.12";
        "home.schausberger.dev" = "100.105.37.12";
      };
    };
    # Legacy data that no live dataset owns: served read-only over SMB and
    # pulled onto the desktop, which is what makes it leave the chassis.
    archive.enable = true;
    backup = {
      enable = true;
      # rpool/eyd/per is sanoid-only on this host: zfstools opted out via
      # com.sun:auto-snapshot=false (persistent dataset property, one-time
      # `zfs set` at property level - its 15-min frequent layer moved here
      # via frequently=8). Retention cut 2026-09-16: monthly 12->3, yearlies
      # dropped; two overlapping engines pinned 144G of snapshot-unique
      # data on rpool (2026-09-15 incident).
      sanoidDatasets."rpool/eyd/per" = {
        frequently = 8;
        hourly = 24;
        daily = 7;
        weekly = 2;
        monthly = 3;
        yearly = 0;
        recursive = true;
      };
      sanoidDatasets."dpool/data" = {
        hourly = 24;
        daily = 7;
        weekly = 4;
        monthly = 12;
        yearly = 1;
      };
      # /home holds private keys, browser sessions and shell history that no
      # repository can reproduce, and it was the only dataset with no replica.
      # Richer retention than rpool/eyd/per because the dataset is small
      # (~5G) and the data is not re-creatable.
      sanoidDatasets."rpool/eyd/home" = {
        frequently = 8;
        hourly = 24;
        daily = 7;
        weekly = 4;
        monthly = 12;
        yearly = 0;
      };
      # Replica retention. syncoid never deletes a target snapshot, so without
      # a policy here each replica keeps everything the source ever pruned
      # (observed: 2678 stale snapshots pinning ~600G on the dpool replica).
      # Monthlies are the long-term layer; finer types stay on the source.
      sanoidDatasets."bpool/backup/data" = {
        hourly = 0;
        daily = 0;
        weekly = 0;
        monthly = 24;
        yearly = 0;
      };
      sanoidDatasets."bpool/backup/per" = {
        hourly = 0;
        daily = 0;
        weekly = 0;
        monthly = 24;
        yearly = 0;
        # The replica is recursive (per/repos and future children). Without
        # this, sanoid prunes only the parent and every received child
        # snapshot the source ages out stays pinned here forever.
        recursive = true;
      };
      sanoidDatasets."bpool/backup/home" = {
        hourly = 0;
        daily = 0;
        weekly = 0;
        monthly = 24;
        yearly = 0;
        recursive = true;
      };
      syncoidCommands = {
        "dpool-data-to-bpool-backup" = {
          source = "dpool/data";
          target = "bpool/backup/data";
        };
        # Recursive carries /per/repos and any later child dataset; a
        # non-recursive daily for rpool/eyd/per is how the desktop's replica
        # silently misses its repos dataset. -u because the unit chroots into
        # RootDirectory: a new child dataset cannot create its mountpoint
        # there, and the replica is read from the pool, not from a mount.
        "rpool-per-to-bpool-backup" = {
          source = "rpool/eyd/per";
          target = "bpool/backup/per";
          recursive = true;
          recvOptions = "u";
        };
        "rpool-home-to-bpool-backup" = {
          source = "rpool/eyd/home";
          target = "bpool/backup/home";
          recvOptions = "u";
        };
      };
      # Success stamps for the dashboard and the staleness rules
      # (modules/system/backup.nix). Each unit writes its file only when it
      # exits 0, so the age is the last completed backup, not the attempt.
      status = {
        enable = true;
        routes = {
          snapshots = {
            unit = "sanoid";
            maxAge = "3h";
            description = "sanoid snapshots";
          };
          data = {
            unit = "syncoid-dpool-data-to-bpool-backup";
            maxAge = "26h";
            description = "dpool/data replica";
          };
          per = {
            unit = "syncoid-rpool-per-to-bpool-backup";
            maxAge = "26h";
            description = "rpool/eyd/per replica";
          };
          home = {
            unit = "syncoid-rpool-home-to-bpool-backup";
            maxAge = "26h";
            description = "rpool/eyd/home replica";
          };
          postgres-immich = {
            unit = "postgresqlBackup-immich";
            maxAge = "26h";
            description = "immich PostgreSQL dump";
          };
          postgres-nextcloud = {
            unit = "postgresqlBackup-nextcloud";
            maxAge = "26h";
            description = "nextcloud PostgreSQL dump";
          };
          zigbee = {
            unit = "zigbee2mqtt-db-backup";
            maxAge = "26h";
            description = "Zigbee2MQTT state";
          };
          archive = {
            unit = "archive-app-sync";
            maxAge = "26h";
            description = "archive app mirror";
          };
          vault-dr = {
            unit = "vaultwarden-dr-generate";
            maxAge = "100d";
            # The artifact is quarterly, but the timer runs weekly: a first
            # success that never happens should page within a week, not 100
            # days.
            firstRunGrace = "7d";
            description = "vaultwarden DR snapshot";
          };
        };
      };
    };
    immich = {
      enable = true;
      host = "0.0.0.0";
      openFirewall = true;
      # mediaLocation keeps the module default (/per/mnt/data/services/immich), so the
      # Media tree stays free for user-curated, externally indexed photos.
      # thumbs and encoded-video are latency-sensitive (served on every timeline scroll).
      # Placing them on NVMe (rpool/eyd/per) avoids random-read stalls on the SMR SATA dpool.
      # Originals stay on dpool where sequential read performance is acceptable.
      thumbsPath = "/per/immich/thumbs";
      encodedVideoPath = "/per/immich/encoded-video";
    };
    monitoring = {
      enable = true;
      alerting.enable = true;
      # Shelly wall-power plugs: static LAN addresses set on the device, cloud
      # disabled. m920q's own plug and the desktop's, both scraped by the json
      # exporter (wall_power_watts / wall_energy_wh_total) for the power
      # benchmark and the Homepage wall-power cards.
      wallPower.plugs = {
        m920q = "192.168.178.12";
        desktop = "192.168.178.11";
      };
    };
    # Loki log aggregation. The desktop is the only remote host that ships its
    # journal here over the LAN, and Loki is unauthenticated, so the firewall
    # rule is scoped to that host instead of opened fleet-wide.
    logging = {
      enable = true;
      clientSources = [desktopHost.ip];
      # SLZB-MR4U syslog sender; 192.168.178.74 is the coordinator's reserved
      # address, the same one its zigbee2mqtt serial port uses.
      syslogSource = "192.168.178.74";
    };
    # Garmin health-data pipeline: InfluxDB store + fetcher + Grafana
    # dashboard. Calendar overlay rides on Nextcloud (calendar.enable
    # defaults to nextcloud.enable).
    garmin.enable = true;
    navidrome = {
      enable = true;
      openFirewall = true;
    };
    jellyfin = {
      enable = true;
      openFirewall = true;
    };
    # Ebook library: Kobo sync for the Clara BW over the LAN (the device
    # cannot run Tailscale), web UI + OPDS through the Caddy tailnet route.
    calibreWeb = {
      enable = true;
      openFirewall = true;
    };
    nextcloud = {
      enable = true;
      host = "0.0.0.0";
      openFirewall = true;
      dataPath = "/per/mnt/data/services/nextcloud";
    };
    caddyProxy = {
      enable = true;
      tailnetDomain = tailnetFqdn;
      # Service hostnames live under the personal domain and terminate TLS
      # with a wildcard certificate from the ACME DNS-01 challenge at
      # Cloudflare. The zone's nameservers must be Cloudflare's and the sops
      # secret acme/cloudflare-dns-token must hold a DNS:Edit token for it.
      publicDomain = "schausberger.dev";
      acmeEmail = "felix@schausberger.dev";
      # The token scoped to Zone:DNS:Edit for schausberger.dev; sops renders
      # it into a 0400 file read by lego.
      acmeEnvironmentFile = config.sops.templates."acme-cloudflare-env".path;
    };
    vaultMount.enable = true;
    syncthingVault = {
      enable = true;
      # pixel-10a; device IDs are public certificate fingerprints, not secrets
      # (pairing also requires the phone's private key and share acceptance).
      phoneDeviceId = "AXUGMSS-2YR4EIS-3MNLW6R-BMB6ZXO-DHGQAJU-PYYZWJM-YASNFNY-TRPDBQ2";
      # WhatsApp runs in the owner profile, so the existing phone device
      # shares its local DB backups; the folder is declared once
      # phoneDeviceId is present.
      whatsapp.enable = true;
    };
    homepage.enable = true;
    homepage.backgroundWallpaperDir = inputs.self.lib.wallpapers.root;
    smartHome = {
      enable = true;
      # SLZB-MR4U radio 1 (EFR32MG26) serves its serial port over TCP in
      # Ethernet mode; 192.168.178.74 is the DHCP address to reserve in the
      # Fritz!Box (MAC 72:af:09:a5:06:0c) so the endpoint never moves.
      coordinatorUrl = "tcp://192.168.178.74:6638";
      # Direct LAN access to Home Assistant for the shared home-network
      # clients: the girlfriend's iPhone (iOS private MAC 46:78:06:33:e6:cb,
      # DHCP-reserved in the Fritz!Box so the address stays). No tailnet
      # requirement for everyday light control.
      lanClients = ["192.168.178.72"];
    };
    # The Prusa MK3S+ is plugged into this host over USB; OctoPrint is the
    # serial/web gateway (loopback + tailnet front), its entities surface in
    # Home Assistant. The printer is controlled from HA or the OctoPrint UI;
    # serial.autoconnect stays off so deploys never touch an ongoing print.
    octoprint.enable = true;
    ntfy.enable = true;
    samba.enable = true;
    vaultwarden = {
      enable = true;
      # Chassis-loss copy: quarterly sops-encrypted snapshot into the Samba
      # share, pulled by the desktop (dr.pull in hosts/desktop/default.nix).
      dr.enable = true;
    };
    tailscale = {
      enable = true;
      # Automated re-login: authKeyFile enables nixpkgs' tailscaled-autoconnect,
      # which runs `up` with the key only while the backend is in
      # NeedsLogin/NeedsMachineAuth/Stopped, so a healthy node never touches it.
      # The reusable key is minted 2026-10-15 and carries the admin console's
      # 90-day limit; authKeyExpires drives the daily rotation reminder, and a
      # key left unrotated degrades re-login back to the console.
      authKeyFile = config.sops.secrets."tailscale/auth-key".path;
      authKeyExpires = "2027-01-14";
      authKeyExpiryNtfyUrl = homelabAlertsUrl;
      # Tailscale SSH for phone/Termux access: tailscaled authenticates
      # tailnet clients by device identity, no key management needed.
      openSSH = true;
      advertiseRoutes = ["192.168.178.0/24"];
      udpGROInterface = "eno1";
      # The phone has dropped off the tailnet for unexplained multi-minute
      # stretches (on the move and, once, on home WiFi). This host is always
      # on, so it probes the phone and timestamps transitions.
      peerMonitor = {
        enable = true;
        peer = "pixel-9a";
        # Local topic is only the fallback: an alert about the tailnet must
        # not depend on the tailnet to reach the phone.
        alertNtfyUrl = homelabAlertsUrl;
        # Same secret file as the maintenance fallback, but inverted order:
        # here the external topic leads (see the option description).
        alertNtfyPrimaryUrlFile = config.modules.system.maintenance.monitoring.secondaryNtfyUrlFile;
      };
    };
    ssh.enable = true;
    zellijWeb = {
      enable = true;
      tailnetDomain = tailnetFqdn;
    };
    opencodeWeb = {
      enable = true;
      tailnetDomain = tailnetFqdn;
    };
  };
}
