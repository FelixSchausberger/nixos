# Chroncal: terminal CalDAV calendar for the homelab session.
#
# Events are synced from RustiCal's `personal` CalDAV collection
# (`/caldav/principal/admin/personal/`), so this module replaces the
# vdirsyncer/khal pair that used to live in pim.nix; tasks stay in cfait
# (modules/home/tui/cfait.nix) and contacts in khard. The config is seeded once
# and then owned by chroncal (the TUI rewrites settings in place), so it must
# stay a regular file rather than a read-only store symlink.
#
# Chroncal stores accounts and credentials in its own state DB/credential
# store, not in this config file, so the account bootstrap below is a one-time
# manual operation per host and deliberately not part of activation. RustiCal
# DAV auth requires an app token (not the frontend password); read it from
# sops via --password-cmd:
#   chroncal account add rustical \
#     --server https://dav.schausberger.dev/caldav/ \
#     --username admin \
#     --password-cmd 'cat ~/.config/sops-nix/secrets/rustical/app-token'
#   chroncal account calendars list rustical
#   chroncal account calendars set rustical --calendar personal \
#     --default personal --yes
# `account add` imports every usable VEVENT/VTODO/VJOURNAL collection, so
# restrict the selection to `personal`: cfait must remain the only task writer
# on `tasks`. After verifying the migrated events, remove the old Nextcloud
# account with `chroncal account remove nextcloud --yes`. Existing hosts have a
# Nextcloud account in the chroncal DB; this file only owns the sync policy.
{
  config,
  lib,
  pkgs,
  ...
}: let
  seededConfig = pkgs.writeText "chroncal-config.toml" ''
    [sync]
    # Record a conflict and keep the local edit instead of letting the
    # unattended timer silently adopt the server version.
    conflict_strategy = "prompt"
  '';
in {
  home.packages = [pkgs.chroncal];

  # `calendar` is the word the user reaches for. Not `cal`: that is
  # util-linux's month printer, and shadowing it would surprise every
  # non-calendar use. Aliases (not abbreviations) keep `calendar` in shell
  # history as typed, matching the cfait `todo` alias.
  programs = {
    fish.shellAliases = lib.mkIf config.programs.fish.enable {
      calendar = "chroncal";
    };
    bash.shellAliases = lib.mkIf config.programs.bash.enable {
      calendar = "chroncal";
    };
  };

  home.activation.chroncalConfig = lib.hm.dag.entryAfter ["writeBoundary"] ''
    target="$HOME/.config/chroncal/config.toml"
    if [ ! -e "$target" ]; then
      $DRY_RUN_CMD ${pkgs.coreutils}/bin/mkdir -p "$(dirname "$target")"
      $DRY_RUN_CMD ${pkgs.coreutils}/bin/install -m 0600 ${seededConfig} "$target"
    fi
  '';

  # The timer owns the sync cadence. `chroncal service install` is not used:
  # it writes units into ~/.config/systemd/user behind Home Manager's back.
  systemd.user.services.chroncal-sync = {
    Unit.Description = "Sync chroncal calendars with CalDAV";
    Service = {
      Type = "oneshot";
      ExecStart = "${pkgs.chroncal}/bin/chroncal sync run";
    };
  };

  systemd.user.timers.chroncal-sync = {
    Unit.Description = "Periodic chroncal CalDAV sync";
    Timer = {
      OnCalendar = "*:0/15";
      Persistent = true;
    };
    Install.WantedBy = ["timers.target"];
  };
}
