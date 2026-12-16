# Shared security configuration for Wayland window managers
# Common security settings used by Niri
{config, ...}: {
  security = {
    # PAM configuration for authentication
    pam.services = {
      # Only unlock the login keyring in PAM when the daemon is enabled here;
      # hosts that force the daemon off (m920q) would otherwise fail every
      # login PAM session with "gkr-pam: couldn't unlock the login keyring".
      login.enableGnomeKeyring = config.services.gnome.gnome-keyring.enable;
    };

    # Polkit for privilege escalation (required for system operations)
    polkit.enable = true;

    # RealtimeKit for real-time scheduling (required by PipeWire)
    rtkit.enable = true;
  };
}
