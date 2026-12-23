# Homelab service modules for the m920q server.
# Each sub-module is opt-in via options.modules.system.homelab.<service>.enable.
# Tailscale and backup are top-level modules (shared across hosts).
{
  imports = [
    ./adguardhome.nix
    ./archive.nix
    ./calibre-web.nix
    ./caddy-proxy.nix
    ./dufs.nix
    ./garmin.nix
    ./homepage.nix
    ./immich.nix
    ./jellyfin.nix
    ./logging.nix
    ./monitoring.nix
    ./navidrome.nix
    ./nextcloud.nix
    ./ntfy.nix
    ./octoprint.nix
    ./opencode-web.nix
    ./rustical.nix
    ./samba.nix
    ./smart-home.nix
    ./syncthing-vault.nix
    ./vault-mount.nix
    ./vaultwarden.nix
    ./zellij-web.nix
    # Hardened sshd, shared with desktop; the host decides whether to enable it.
    ../ssh.nix
  ];
}
