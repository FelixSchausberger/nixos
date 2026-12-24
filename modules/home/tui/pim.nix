# Local contact stack for the homelab session: vdirsyncer pulls RustiCal's
# `contacts` CardDAV address book once per host; khard then works offline
# against the synced vdir. Events are handled by chroncal
# (modules/home/tui/chroncal.nix) and tasks by cfait (modules/home/tui/cfait.nix),
# both directly over CalDAV.
#
# First run per host needs address-book discovery (it prompts to create the
# missing local collection directory, answer y):
#   vdirsyncer discover contacts_rustical
# Until then the vdirsyncer timer fails with "Please run vdirsyncer discover".
# Existing hosts still have the old `contacts_nextcloud` local vdir: after the
# RustiCal collection is populated and synced, remove the old vdir directory
# (and khard's reference to it) once the contacts are verified.
{
  config,
  pkgs,
  ...
}: let
  rusticalDav = "https://dav.schausberger.dev";
  # The app token never enters the nix store: the generated vdirsyncer
  # config only carries the command that reads the decrypted secret at
  # runtime via cat. The reader must not be a package store path: vdirsyncer
  # hashes the pair config into its discovery cache and refuses to sync once
  # the config changes, so `${pkgs.coreutils}/bin/cat` would invalidate that
  # cache on every coreutils rebuild and stop contacts until a human ran
  # `vdirsyncer discover` again. The profile path is stable across rebuilds,
  # and coreutils is a direct dependency so the binary is always present.
  passwordCommand = [
    "${config.home.profileDirectory}/bin/cat"
    config.sops.secrets."rustical/app-token".path
  ];
in {
  sops.secrets."rustical/app-token" = {};

  home.packages = [pkgs.coreutils];

  programs = {
    vdirsyncer.enable = true;
    khard.enable = true;
  };

  services.vdirsyncer.enable = true;

  accounts.contact.accounts.rustical = {
    remote = {
      type = "carddav";
      # RustiCal CardDAV collection under the admin principal.
      url = "${rusticalDav}/carddav/principal/admin/contacts/";
      userName = "admin";
      inherit passwordCommand;
    };
    vdirsyncer = {
      enable = true;
      conflictResolution = "remote wins";
    };
    khard.enable = true;
  };
}
