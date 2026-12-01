# Local Maildir mirror of mailbox.org on the always-on m920q.
#
# The live mailbox is not a backup: a deleted message is gone after the 7-day
# service backup, and that backup has no availability guarantee. This mirror
# keeps every message on rpool/eyd/home, which sanoid snapshots and syncoid
# replicates to bpool/backup/home. mbsync is the only consumer; this is not a
# mail client account, so Thunderbird and himalaya never see it.
#
# remove/expunge stay at none on purpose: a message deleted on the server stays
# in the archive, which is the point of an archive. create=maildir allows new
# server folders (the alias folders) to appear locally without ever creating
# anything on the server.
{
  config,
  lib,
  pkgs,
  ...
}: let
  # Reuse the himalaya app password for the first archive; the IMAP side is the
  # only one mbsync uses. A dedicated IMAP-only app password is a later
  # hardening step, not a blocker.
  passwordCommand = [
    "${pkgs.coreutils}/bin/cat"
    config.sops.secrets."mailbox/himalaya-m920q".path
  ];
in {
  config = lib.mkIf config.programs.himalaya.enable {
    accounts.email.accounts.archive = {
      address = "felix@schausberger.dev";
      realName = "Felix Schausberger (archive)";
      userName = "felix@schausberger.dev";
      primary = false;
      inherit passwordCommand;

      imap = {
        host = "imap.mailbox.org";
        port = 993;
        tls.enable = true;
        tls.useStartTls = false;
        authentication = "plain";
      };

      folders = {
        inbox = "INBOX";
        sent = "Sent";
        drafts = "Drafts";
        trash = "Trash";
      };

      # Relative to the Home Manager maildir base (~/Maildir by default), so
      # the archive lands on the home dataset and inherits its snapshots and
      # bpool replica.
      maildir.path = "mail-archive";

      mbsync = {
        enable = true;
        create = "maildir";
        remove = "none";
        expunge = "none";
        # A bare Channel is not synced by `mbsync --all`; the timer would run
        # and do nothing. Wrap it in a group so --all has something to sync.
        # The group channel does not inherit the account-level create/remove/
        # expunge settings, so set them here explicitly.
        groups.archive.channels.main = {
          patterns = ["*"];
          extraConfig = {
            Create = "Near";
            Remove = "None";
            Expunge = "None";
            SyncState = "*";
          };
        };
      };
    };

    programs.mbsync.enable = true;

    services.mbsync = {
      enable = true;
      frequency = "daily";
      # systemd runs ExecStartPre without a PATH; the bare `mkdir` failed with
      # 203/EXEC on the first archive timer run.
      preExec = "${pkgs.coreutils}/bin/mkdir -p %h/Maildir/mail-archive";
    };

    # The module's default `mbsync --all --verbose` only walks groups and
    # proved unreliable with this channel; sync the channel by name, which is
    # the command the manual archive test used.
    systemd.user.services.mbsync.Service.ExecStart = lib.mkForce "${pkgs.isync}/bin/mbsync archive-main";
  };
}
