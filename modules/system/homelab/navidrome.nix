{
  inputs,
  config,
  lib,
  ...
}: let
  cfg = config.modules.system.homelab.navidrome;
  inherit
    (lib)
    mkIf
    mkEnableOption
    mkOption
    types
    ;
in {
  options.modules.system.homelab.navidrome = {
    enable = mkEnableOption "Navidrome music streaming server";

    musicFolder = mkOption {
      type = types.str;
      default = "/per/mnt/data/media/music";
      description = "Path to music library for Navidrome to scan";
    };

    port = mkOption {
      type = types.port;
      default = inputs.self.lib.homelabPorts.navidrome;
      description = "HTTP port for Navidrome web UI and Subsonic API";
    };

    openFirewall = mkOption {
      type = types.bool;
      default = false;
      description = "Open firewall for Navidrome HTTP port";
    };
  };

  config = mkIf cfg.enable {
    services.navidrome = {
      enable = true;
      inherit (cfg) openFirewall;
      settings = {
        Address = "0.0.0.0";
        Port = cfg.port;
        MusicFolder = cfg.musicFolder;
        # Serve every route under /navidrome so Caddy can keep the prefix
        # (mkKeepRoute in caddy-proxy.nix). Without a base path Navidrome's
        # root-absolute redirects (/ -> /app/) and API calls (/auth/login)
        # escape the stripped route and hit the Immich catch-all instead.
        # The prefix is mandatory for clients, not optional: a GET to /rest
        # on the direct port answers 302 into the SPA shell, and a Subsonic
        # client (which expects XML/JSON and does not follow redirects)
        # reports that as a silent connection failure with nothing in the
        # journal. Point clients at http://<host>:4533/navidrome or
        # <tailnetDomain>/navidrome.
        #
        # With a publicDomain each service owns its hostname, so the empty
        # base URL is correct there and the prefix would double it.
        BaseURL =
          if config.modules.system.homelab.caddyProxy.publicDomain != null
          then ""
          else "/navidrome";
        EnableInsightsCollector = false;
        EnableDownloads = true;
        AutoImportPlaylists = false;
        # The periodic scan lives under Scanner in 0.64; a top-level
        # ScanSchedule is warned about and ignored, leaving only the file
        # watcher scanning.
        Scanner.Schedule = "@every 30m";
        TranscodingCacheSize = "100MB";
      };
    };

    # Precomputed Subsonic token digest (md5(password + salt)) for the
    # Homepage widget; the account password itself never leaves sops.
    sops.secrets."navidrome/token" = {};

    # Navidrome reads the library as its own system user, which is neither the
    # file owner nor (historically) in the owner's group, so a track imported
    # with restrictive modes (0740 schausberger:schausberger) fails every play
    # with "permission denied". Two layers keep the library readable:
    #   - group schausberger covers files that arrive group-readable (the
    #     historical import mode) and moved-in files, which keep their own
    #     modes and do not inherit the ACL below;
    #   - the tmpfiles ACL grants navidrome read on the library root and, via
    #     the default ACL, on everything created under it (same pattern as the
    #     dufs data share). Import new music with group/other-readable modes (plain
    #     `cp`, or chmod -R g+rX after rsync -a); if the library is recreated,
    #     `setfacl -R -m u:navidrome:rX,d:u:navidrome:rX <library>` restores
    #     access without a rebuild.
    users.users.navidrome.extraGroups = ["users" "schausberger"];

    systemd.tmpfiles.rules = [
      "a+ ${cfg.musicFolder} - - - - u:navidrome:rX,d:u:navidrome:rX"
    ];

    environment.persistence."/per".directories = [
      "/var/lib/navidrome"
    ];
  };
}
