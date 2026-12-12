{pkgs, ...}: {
  # WSL headless profile: TUI-only work environment.
  imports = [
    ../../../modules/home/tui-only.nix
  ];

  # Feature-based configuration for WSL development environment
  features = {
    development = {
      enable = true;
      languages = [
        "nix"
        "python"
        "go"
        "rust"
        "javascript"
      ];
    };
  };

  # WSL-specific home configuration
  # Focus on terminal applications and CLI tools
  programs = {
    # Link handler: the GUI module that declares the text/html default is not
    # imported here, so xdg-open has no handler to fall back to. Windows interop
    # is available on this host, and Explorer routes a URL argument to the
    # Windows default browser. newsboat appends the URL when the value carries
    # no %u placeholder.
    newsboat.browser = "/mnt/c/Windows/explorer.exe";

    # Enhanced shell experience
    fish.enable = true;
    starship.enable = true;
    zoxide.enable = true;

    # Git configuration (likely already in shared.nix)
    git.enable = true;
  };

  # Interactive homelab access: ssh over the LAN, then over the tailnet, then
  # the Zellij web attach. The LAN alias carries a 3s ConnectTimeout
  # (modules/home/tui/git.nix) because its RFC1918 address is unroutable off
  # the home network, so the tailnet attempt costs one bounded stall and
  # reaches m920q from anywhere. Only ssh's 255 exit status means the
  # transport failed; anything else is the remote session's own status and
  # must not open a second connection. `zr` attaches over HTTPS with its own
  # reconnect loop. Plain ssh stays available for scripts and scp.
  programs.fish.functions.m920q = {
    body = ''
      command ssh m920q $argv
      set -l __m920q_status $status
      if test $__m920q_status -ne 255
        return $__m920q_status
      end

      command ssh m920q-tail $argv
      set __m920q_status $status
      if test $__m920q_status -ne 255
        return $__m920q_status
      end

      echo "m920q: ssh could not reach the homelab over the LAN or the tailnet, attaching through the Zellij web transport" >&2
      zr
    '';
    description = "Homelab session: ssh over LAN or tailnet, falling back to the Zellij web attach";
  };

  # WSL-specific home configuration
  home = {
    packages = with pkgs; [
      lazyssh
    ];

    sessionVariables = {
      # Link handlers for TUI tools: `gh browse` and other BROWSER consumers
      # would fall back to xdg-open, which has no handler on this host (see
      # the newsboat.browser override above for the same reason), and
      # circumflex reads CLX_BROWSER before xdg-open for its o/c keys.
      # Explorer routes a URL argument to the Windows default browser.
      BROWSER = "/mnt/c/Windows/explorer.exe";
      CLX_BROWSER = "/mnt/c/Windows/explorer.exe";
    };
  };
}
