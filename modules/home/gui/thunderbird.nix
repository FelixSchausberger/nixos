# Thunderbird is declared, not hand-configured. The mailbox.org account and its
# sender identities come from modules/home/mail.nix; the RustiCal calendar and
# address book are declared here because Thunderbird is their only GUI consumer.
#
# Passwords stay out of the store. Thunderbird has no password-command hook, so
# it prompts once per account (mail, calendar, contacts) and keeps the app
# tokens in its own NSS store; the password commands below stay for the account
# declarations. RustiCal DAV endpoints authenticate with a principal id and an
# app token, not the frontend password. Existing Thunderbird profiles retain
# their old Nextcloud account entries: remove those calendar/contact entries
# (and stored passwords) after the RustiCal accounts are verified.
{
  config,
  lib,
  pkgs,
  ...
}: let
  rusticalToken = [
    "${pkgs.coreutils}/bin/cat"
    config.sops.secrets."rustical/app-token".path
  ];
in {
  config = lib.mkIf (config.features.communication.enable && builtins.elem "email" config.features.communication.protocols) {
    programs.thunderbird = {
      enable = true;

      profiles.default = {
        isDefault = true;
        # Mail first, then the RustiCal calendar; accounts are auto-included
        # from accounts.email.accounts and accounts.calendar.accounts.
        accountsOrder = ["schausberger"];
        calendarAccountsOrder = ["rustical"];
      };
    };

    # Required by the calendar module; mirrors the contacts base path.
    accounts.calendar.basePath = ".local/share/calendars";

    accounts.calendar.accounts.rustical = {
      primary = true;
      remote = {
        type = "caldav";
        # The "personal" collection under the admin principal; chroncal reads
        # the same collection directly.
        url = "https://dav.schausberger.dev/caldav/principal/admin/personal/";
        userName = "admin";
        passwordCommand = rusticalToken;
      };
      thunderbird.enable = true;
    };

    # The CardDAV account itself is declared in modules/home/tui/pim.nix.
    accounts.contact.accounts.rustical.thunderbird.enable = true;

    # A mailto: link belongs to the mail client, not the browser. Zen used to
    # claim the scheme, which looped xdg-open back into Zen.
    xdg.mimeApps.defaultApplications."x-scheme-handler/mailto" = ["thunderbird.desktop"];
  };
}
