{
  pkgs,
  lib,
  config,
  ...
}: let
  safeNotifySend = import ../../../home/lib/safe-notify-send.nix {inherit pkgs config;};
  safeNotifyBin = "${safeNotifySend}/bin/safe-notify-send";
in {
  imports = [
    ./helix # Post-modern modal text editor
    ./editors # Shared language data + default-editor policy (nvedit -> Neovim)
    ./nixvim # Neovim configuration (nixvim): LSP, format-on-save, treesitter
    ./ttt # Terminal Text Tool: the terminal IDE
    ./tuicr # Code review TUI: reviews local diffs and forge PRs, exports to GitHub/GitLab via CLI
    ./yazi # Blazing fast terminal file manager written in Rust, based on async I/O
    ./bluetui.nix # Bluetooth TUI management tool (kept separate due to config)
    ./ai-assistants # AI coding assistants (OpenCode) with shared MCP servers and behaviors
    ./fd.nix # A simple, fast and user-friendly alternative to find
    ./git.nix # Distributed version control system
    ./jujutsu.nix # Git-compatible DVCS that is both simple and powerful
    ./markdown-oxide.nix # Markdown LSP server inspired by Obsidian
    ./vault.nix # Vault access path for terminal tooling (DAV mount override)
    ./monitoring.nix # Modern system monitoring and performance tools
    ./nh.nix # Yet another Nix CLI helper - Modern replacement for nixos-rebuild
    ./newsboat.nix # Terminal feed reader used as the Hacker News reading queue
    ./rbw.nix # Unofficial Bitwarden CLI for password management
    ./rclone.nix # Sync files and directories to and from major cloud storage
    ./amt.nix # Intel AMT SOL for m920q (amtterm + amttool via sops)
    ./sops.nix # Simple and flexible tool for managing secrets
    ./chroncal.nix # CalDAV calendar TUI (events are synced directly, not via vdirsyncer)
    ./cfait.nix # CalDAV task manager TUI (tasks are synced directly, not via vdirsyncer)
    ./mail-archive.nix # Daily mbsync mirror of mailbox.org into ~/Maildir/mail-archive
    ./pim.nix # Nextcloud CardDAV sync (vdirsyncer) + khard
    ./spotify-player.nix # Terminal-based Spotify client with full feature parity
    ./typix.nix # Typst: A markup-based typesetting system
    ./windows-terminal.nix # Windows Terminal settings deployment to Windows
    ./zenppuccin-windows.nix # Zenppuccin theme deployment to Windows Zen profiles
    ./zellij.nix # Terminal multiplexer with modern features
    ./zellij-client-reap.nix # Detach attach clients whose transport died
    ./zellij-quota-bridge.nix # Push OpenCode Go quota into the zjstatus bar
    ./zellij-remote.nix # Remote attach helper for the homelab Zellij web server
    ./cachix.nix # Cachix CLI for on-demand cache pushes
    ./vitals.nix # Vitals health monitoring daemon + CLI
  ];

  programs = {
    home-manager.enable = true; # A Nix-based user environment configurator
    nix-index.enable = true; # A files database for nixpkgs

    # Enable modern monitoring tools (includes bottom configuration)
    monitoring.enable = true;

    pay-respects = {
      enable = true;
      enableBashIntegration = true;
      enableFishIntegration = true;
      options = [
        "--alias"
        "f"
      ];
    };
  };

  home.packages = with pkgs; [
    cacert # CA certificates for TLS connections
    circumflex # Terminal Hacker News browser (clx), reads article and comment threads in place
    dssh # Dead-simple SSH connection manager CLI and TUI
    fclones # Efficient Duplicate File Finder and Remover
    gh # GitHub CLI - pull requests, issues, releases, and more
    lazyjournal # TUI for journalctl, file system logs, as well as Docker and Podman containers
    lstr # Fast, minimalist directory tree viewer written in Rust
    impala # WiFi TUI management tool
    iwd # Modern WiFi daemon (needed by impala)
    nix-diff # Tool to explain why two Nix derivations differ
    nix-inspect # Interactive TUI for inspecting nix configs
    nix-olde # Show details about outdated packages in your NixOS system
    nix-tree # Interactively browse the dependency graph of Nix derivations
    ouch # A CLI for easily compressing and decompressing files and directories
    outfieldr # Fast TLDR client in Zig (34x faster than tealdeer, no certificate issues)
    pik # Process Interactive Kill
    ripgrep # Utility that combines the usability of The Silver Searcher with the raw speed of grep
    # rip2 provides bin/rip; ai-assistants/safe-rm.nix also installs rip2, and
    # buildEnv collides when both rm-improved and rip2 ship bin/rip. rip2 is a
    # drop-in superset of rm-improved (same --graveyard/-s/-u/-d/-i flags).
    rip2
    scooter # Interactive find and replace in the terminal
    systemd-manager-tui # Program for managing systemd services through a tui
    typst # New markup-based typesetting system that is powerful and easy to learn
    xdg-utils # Set of command line tools that assist applications with a variety of desktop integration tasks
  ];

  services = {
    # Prebuilds and caches the root flake's devShell for .envrc.
    lorri.enable = true;
  };

  home.sessionPath = lib.mkBefore ["$HOME/.local/bin"];

  home.file.".local/bin/notify-send" = {
    executable = true;
    text = ''
      #!${pkgs.bash}/bin/bash
      exec ${safeNotifyBin} "$@"
    '';
  };

  # Shell health check activation script
  # Runs after packages are linked to ensure they're available in PATH
  home.activation.shellHealthCheck = lib.hm.dag.entryAfter ["writeBoundary"] ''
    run echo "Running shell configuration health check..."

    # Set PATH to include new generation packages
    export PATH="$newGenPath/home-path/bin:$PATH"

    # Mark as activation context so health check skips tests that hang
    export HM_ACTIVATION=1

    # Run health check with proper PATH - make it non-fatal (warnings only).
    # procps is not part of the activation PATH the way it is in a login shell
    # (the NixOS system path supplies it there), so the zellij-detection check
    # for pgrep would warn on every activation without this entry.
    if run env PATH="${pkgs.kdlfmt}/bin:${pkgs.procps}/bin:$PATH" ${pkgs.fish}/bin/fish /per/etc/nixos/tools/scripts/shell-health-check.fish; then
      run echo "Shell health check passed"
    else
      run echo "Shell health check found issues (non-fatal during activation)"
      run echo "   Review warnings above - system will still activate"
    fi
  '';
}
