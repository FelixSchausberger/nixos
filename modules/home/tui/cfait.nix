# Cfait: terminal CalDAV task manager for the homelab session.
#
# Tasks are synced from RustiCal's VTODO collection
# (`/caldav/principal/admin/tasks/`), so this module replaces the
# vdirsyncer/todoman task pair that used to live in pim.nix; chroncal handles
# events. The config is seeded once and then owned by cfait (it rewrites
# settings in place), so it must stay a regular file rather than a read-only
# store symlink.
#
# RustiCal DAV auth requires an app token, not the frontend password. The
# token is read at sync time from sops, never copied into the store. Existing
# regular `~/.config/cfait/config.toml` files on each TUI host were seeded
# against Nextcloud: after RustiCal's `tasks` collection exists, update `url`,
# `password_command` and `default_calendar` (or delete the file to re-seed,
# preserving any cfait-owned settings first), then run a sync.
{
  config,
  inputs,
  lib,
  pkgs,
  ...
}: let
  cfait = inputs.self.packages.${pkgs.stdenv.hostPlatform.system}.cfait;

  # Same app token as the rest of the PIM stack: the secret is read at sync
  # time, never copied into the store.
  passwordCommand = "${pkgs.coreutils}/bin/cat ${
    config.sops.secrets."rustical/app-token".path
  }";

  seededConfig = pkgs.writeText "cfait-config.toml" ''
    url = "https://dav.schausberger.dev/caldav/"
    username = "admin"
    password_command = "${passwordCommand}"
    default_calendar = "/caldav/principal/admin/tasks/"
    # Without this cfait stays in local-only mode and never contacts RustiCal.
    enable_local_mode = false
  '';
in {
  home.packages = [cfait];

  # The upstream name is easy to forget; `todo` is the verb the user reaches
  # for. Aliases (not abbreviations) keep `todo` in shell history as typed.
  programs = {
    fish.shellAliases = lib.mkIf config.programs.fish.enable {
      todo = "cfait";
    };
    bash.shellAliases = lib.mkIf config.programs.bash.enable {
      todo = "cfait";
    };
  };

  home.activation.cfaitConfig = lib.hm.dag.entryAfter ["writeBoundary"] ''
    target="$HOME/.config/cfait/config.toml"
    if [ ! -e "$target" ]; then
      $DRY_RUN_CMD ${pkgs.coreutils}/bin/mkdir -p "$(dirname "$target")"
      $DRY_RUN_CMD ${pkgs.coreutils}/bin/install -m 0600 ${seededConfig} "$target"
    fi
  '';
}
