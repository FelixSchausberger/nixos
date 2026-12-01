# One mailbox.org account consumed by every client. Thunderbird renders it on
# GUI hosts, himalaya on the headless ones; both read the same address, server
# settings and sender aliases from here.
#
# The app password never enters the nix store. Himalaya reads the sops secret at
# runtime through passwordCommand; Thunderbird has no password-command hook, so
# its copy stays in its own NSS password store and is entered once.
{
  config,
  lib,
  pkgs,
  ...
}: let
  address = "felix@schausberger.dev";
  realName = "Felix Schausberger";

  # mailbox.org rejects a sender that is not an alias on the account, so every
  # address here must exist under All settings > Email addresses first.
  aliases = [
    "finance@schausberger.dev"
    "shopping@schausberger.dev"
    "socials@schausberger.dev"
    "gaming@schausberger.dev"
    "dev@schausberger.dev"
    "admin@schausberger.dev"
    "news@schausberger.dev"
    "ai@schausberger.dev"
  ];
  himalayaPassword = config.sops.secrets."mailbox/himalaya-m920q".path;
in {
  config = {
    accounts.email.accounts.schausberger = {
      inherit address realName aliases;

      userName = address;
      primary = true;

      # IMAP and SMTP both authenticate with the full address; mailbox.org has
      # no per-alias credentials. The app password is scoped to IMAP/SMTP.
      imap = {
        host = "imap.mailbox.org";
        port = 993;
        tls.enable = true;
        tls.useStartTls = false;
        authentication = "plain";
      };
      smtp = {
        host = "smtp.mailbox.org";
        port = 465;
        tls.enable = true;
        tls.useStartTls = false;
        authentication = "plain";
      };

      # The names mailbox.org exposes over IMAP; the himalaya module maps these
      # to the role aliases it needs.
      folders = {
        inbox = "INBOX";
        sent = "Sent";
        drafts = "Drafts";
        trash = "Trash";
      };

      # Only the headless client consumes the password command; Thunderbird
      # ignores it. Gating it here also keeps the secret undeclared on hosts
      # that run neither client.
      passwordCommand = lib.mkIf config.programs.himalaya.enable ["${pkgs.coreutils}/bin/cat" himalayaPassword];

      thunderbird.enable = true;
      himalaya.enable = true;

      # The himalaya module maps servers and folders but not the From header;
      # set it on the account so `message send` has an identity. Sent copies
      # are explicit because mailbox.org's SMTP submission does not file them,
      # and 50 envelopes is a more useful default than 25 on a terminal.
      himalaya.settings = {
        email = address;
        display-name = realName;
        envelope.list."page-size" = 50;
        message.send."save-copy" = "sent";

        # ManageSieve, used by `himalaya sieve` to upload and activate the
        # alias-sorting script in tools/mail/aliases.sieve. mailbox.org runs
        # Dovecot Pigeonhole on the standard port; the email app password
        # authenticates there as well.
        sieve.server = "sieve://imap.mailbox.org:4190";
        sieve.sasl.plain.username = address;
        sieve.sasl.plain.password.command = "${pkgs.coreutils}/bin/cat ${himalayaPassword}";
      };
    };

    sops.secrets."mailbox/himalaya-m920q" = lib.mkIf config.programs.himalaya.enable {};
  };
}
