# smartd warning script shared by the m920q and the desktop.
#
# The m920q posts to its loopback ntfy listener; the desktop posts to the
# m920q's tailnet address because it runs no ntfy listener of its own and the
# m920q firewall closes the LAN port (only loopback and tailscale0 are trusted).
# smartd runs the script with the SMARTD_* variables for the failing device.
{
  pkgs,
  url,
}:
pkgs.writeShellScript "ntfy-smart-notify" ''
  exec ${pkgs.curl}/bin/curl -s -o /dev/null \
    -H "Title: SMART Alert: $SMARTD_DEVICESTRING" \
    -H "Priority: urgent" \
    -H "Tags: warning,cd" \
    -d "$SMARTD_FAILTYPE on $SMARTD_DEVICESTRING: $SMARTD_MESSAGE" \
    ${url}
''
