# Thunderbird is declared, not hand-configured. The mailbox.org account and its
# sender identities come from modules/home/mail.nix; the Nextcloud calendar and
# address book are declared here because Thunderbird is their only GUI consumer.
#
# Passwords stay out of the store. Thunderbird has no password-command hook, so
# it prompts once per account (mail, calendar, contacts) and keeps the app
# passwords in its own NSS store. The address book itself is the vdirsyncer one
# from modules/home/tui/pim.nix; this module only opts it into Thunderbird.
{
  config,
  lib,
  pkgs,
  ...
}: let
  ncPassword = [
    "${pkgs.coreutils}/bin/cat"
    config.sops.secrets."nextcloud/calendar-app-password".path
  ];
in {
  config = lib.mkIf (config.features.communication.enable && builtins.elem "email" config.features.communication.protocols) {
    programs.thunderbird = {
      enable = true;

      profiles.default = {
        isDefault = true;
        # Mail first, then the Nextcloud calendar; accounts are auto-included
        # from accounts.email.accounts and accounts.calendar.accounts.
        accountsOrder = ["schausberger"];
        calendarAccountsOrder = ["nextcloud"];
      };
    };

    # Required by the calendar module; mirrors the contacts base path.
    accounts.calendar.basePath = ".local/share/calendars";

    accounts.calendar.accounts.nextcloud = {
      primary = true;
      remote = {
        type = "caldav";
        # The "personal" collection under the admin user; chroncal reads the
        # same collection directly.
        url = "https://cloud.schausberger.dev/remote.php/dav/calendars/admin/personal/";
        userName = "admin";
        passwordCommand = ncPassword;
      };
      thunderbird.enable = true;
    };

    # The CardDAV account itself is declared in modules/home/tui/pim.nix.
    accounts.contact.accounts.nextcloud.thunderbird.enable = true;

    # A mailto: link belongs to the mail client, not the browser. Zen used to
    # claim the scheme, which looped xdg-open back into Zen.
    xdg.mimeApps.defaultApplications."x-scheme-handler/mailto" = ["thunderbird.desktop"];
  };
}
