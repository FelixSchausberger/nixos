{
  config,
  lib,
  ...
}: {
  options.modules.system.ssh = {
    enable = lib.mkEnableOption "Hardened SSH server configuration";
    # Socket activation keeps no sshd daemon between connections and lets an
    # activation switch leave live sessions untouched.
    socketActivation = lib.mkEnableOption "Socket-activated sshd";
  };

  config = lib.mkIf config.modules.system.ssh.enable {
    services.openssh = {
      # Host keys and the always-on enable flag are owned by the baseline
      # module (modules/system/core/security/ssh.nix); this module only tightens the
      # daemon policy for hosts that opt in, so the two never define the same
      # hostKeys list.
      enable = true;
      startWhenNeeded = config.modules.system.ssh.socketActivation;

      settings = {
        PasswordAuthentication = false;
        KbdInteractiveAuthentication = false;
        PermitRootLogin = "no";
        MaxAuthTries = 3;
        LoginGraceTime = 30;
        ClientAliveInterval = 120;
        ClientAliveCountMax = 3;
        X11Forwarding = false;
        PrintMotd = false;
        # Ghostty's ssh-env feature forwards these via SendEnv; sshd drops
        # any variable not accepted here.
        AcceptEnv = ["COLORTERM" "TERM_PROGRAM" "TERM_PROGRAM_VERSION"];
        Ciphers = [
          "chacha20-poly1305@openssh.com"
          "aes256-gcm@openssh.com"
          "aes128-gcm@openssh.com"
        ];
        # mlkem768x25519-sha256 is the OpenSSH >= 10.0 default hybrid: it can
        # only be stronger than X25519, never weaker, and without it every
        # OpenSSH >= 10.1 client prints the store-now-decrypt-later warning.
        # The classical entries remain for clients that predate it.
        KexAlgorithms = [
          "mlkem768x25519-sha256"
          "curve25519-sha256"
          "curve25519-sha256@libssh.org"
          "diffie-hellman-group14-sha256"
        ];
        Macs = [
          "hmac-sha2-256-etm@openssh.com"
          "hmac-sha2-512-etm@openssh.com"
          "umac-128-etm@openssh.com"
        ];
      };
    };

    systemd.tmpfiles.rules = [
      "d /per/etc/ssh 0755 root root -"
    ];
  };
}
