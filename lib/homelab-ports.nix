# Canonical port defaults for homelab services.
# Single source of truth: VM tests and namaka drift checks reference these values.
{
  immich = 2283; # modules/system/homelab/immich.nix
  navidrome = 4533; # modules/system/homelab/navidrome.nix
  calibreWeb = 8084; # modules/system/homelab/calibre-web.nix
  zellij = 8083; # modules/system/homelab/zellij-web.nix (loopback, Tailscale Serve terminates TLS)
  garminInflux = 8087; # modules/system/homelab/garmin.nix
  grafana = 3001; # modules/system/homelab/monitoring.nix
  adguard = 3000; # modules/system/homelab/adguardhome.nix
  nextcloud = 8081; # modules/system/homelab/nextcloud.nix
  rustical = 8082; # modules/system/homelab/rustical.nix (8088 is InfluxDB meta)
  dufs = 8089; # modules/system/homelab/dufs.nix (loopback, Caddy terminates TLS)
  archive = 8090; # modules/system/homelab/archive.nix (read-only dufs endpoint)
  seedvault = 8091; # modules/system/homelab/dufs.nix (writable Seedvault endpoint)
  homepage = 3002; # modules/system/homelab/homepage.nix
  homeAssistant = 8123; # modules/system/homelab/smart-home.nix
  zigbee2mqtt = 8085; # modules/system/homelab/smart-home.nix
  loki = 3100; # modules/system/homelab/logging.nix
  syslog = 1514; # modules/system/homelab/logging.nix
  octoprint = 5000; # modules/system/homelab/octoprint.nix
  mediaKiosk = 8790; # modules/system/media-kiosk (loopback kiosk API)
}
