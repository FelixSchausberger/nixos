{
  lib,
  pkgs,
  config,
  inputs,
  ...
}: {
  # Server home profile: TUI-first dev environment, plus the pieces needed by
  # the on-demand niri projector session (see ./niri.nix). The full desktop app
  # suite is deliberately not imported here.

  # Agent control plane: the herd of opencode agents lives in the herdr
  # session server (tui.herdr.server - an always-on user unit with
  # reboot-like restart semantics, see the unit comment) so the desktop
  # and remote SSH attaches view the same panes. The vendored
  # opencode integration feeds herdr lifecycle state (working/blocked/done)
  # and records session ids for resume-after-restart; without it the state
  # sidebar falls back to screen-manifest detection and a deploy loses
  # resumable sessions.
  tui.herdr.server.enable = true;
  tui.herdr.opencodeIntegration.enable = true;

  # Rex personal server for the Windows alpha client. It runs as this account,
  # so its terminals keep the user's files and jj workspaces; the NixOS shared
  # server would run every program as the rex account. herdr remains the
  # default agent surface while the Rex Windows/SSH path and the restart gate
  # are validated; rookery rex is the backend that can replace it.
  tui.rex.server.enable = true;

  # Rexume turns Rex panes into bounded worker rounds: the orchestrator gets
  # a result and a blocked notice instead of reading a transcript. It runs on
  # the server host because it watches that server's panes and processes.
  tui.rexume.enable = true;

  # The phone subscribes to the homelab-alerts topic; the daily board digest
  # rides that broker so waiting/in-review/unclean workspaces reach the phone
  # even after a week away. m920q is the only host whose loopback ntfy is the
  # phone's broker.
  tui.jujutsu.boardDigest.enable = true;

  features = {
    development = {
      enable = true;
      # Rust devshells work out of the box via direnv; no global toolchain needed
      languages = [
        "nix"
        "rust"
      ];
    };
  };

  programs = {
    fish.enable = true;
    starship.enable = true;
    zoxide.enable = true;
    git.enable = true;

    # Headless mail reader for the homelab: IMAP/SMTP straight to mailbox.org,
    # no local store. The account and its sender aliases live in
    # modules/home/mail.nix; the app password comes from sops at runtime.
    himalaya.enable = true;

    direnv = {
      enable = true;
      nix-direnv.enable = true;
    };

    # Opt new sessions into being shareable through the zellij web server
    # (served via Tailscale Serve on this host). The web server itself is the
    # systemd service modules.system.homelab.zellijWeb.
    zellij.settings.web_sharing = "on";
  };

  # Paired with the system-side disable in hosts/m920q/default.nix: the niri
  # modules enable the keyring by default, but this host never has a PAM
  # password to unlock it and nothing stores secrets there.
  services.gnome-keyring.enable = lib.mkForce false;

  # opencode scopes sessions by working directory, and its web UI lists only
  # the project matching the server's CWD (default $HOME). Pinning the shared
  # server to the config repo makes TUI (`oc`) and phone-facing web UI show
  # the same sessions.
  systemd.user.services.opencode-web.Service.WorkingDirectory = "/per/etc/nixos";

  # Agent tool calls run in the shared server, but their shell environment
  # comes from the login shell; this directory warms the profile there and the
  # tool-shell wrapper loads it per call instead of relying on the tab's direnv.
  ai-assistants.opencode.sharedServer.devShell = "/per/etc/nixos";

  home = {
    shellAliases = {
      just = "just --justfile /per/etc/nixos/justfile --working-directory /per/etc/nixos";
    };

    sessionVariables = {
      VITALS_URL = "http://127.0.0.1:8080";
    };

    packages = with pkgs; [
      # System monitoring
      btop
      ncdu
      duf
      iotop
      nethogs
      lsof
      smartmontools

      # Power/CPU monitoring
      linuxPackages.turbostat # Per-CPU frequency and C-state statistics

      # Network tools
      nmap
      dig
      wget
      curl

      # File sharing management
      samba # provides smbclient, smbpasswd, net

      # Remote coding from phone via SSH
      (config.ai-assistants.safeRm.wrap inputs.claude-code-nix.packages.${pkgs.stdenv.hostPlatform.system}.default)

      # Terminal reader for the Obsidian vault; editing opens in NixVim
      basalt

      # Vitals health monitoring CLI
      inputs.vitals.packages.${pkgs.stdenv.hostPlatform.system}.cli
    ];
  };

  # The root vault's .obsidian is a Nextcloud external-storage folder that
  # desktop clients two-way sync, and the running app rewrites its config, so
  # three writers share the same JSON: nix, Obsidian here, and Obsidian on the
  # synced devices. A copy written here bypasses the Nextcloud API and lands as
  # a server-side change underneath the client's copy; the client resolves that
  # by keeping the server version and renaming the local file to a conflicted
  # copy, which silently drops the declared values and repeats on every switch.
  # Nix therefore only seeds settings that are absent and never re-applies them:
  # the declaration is the initial default, Obsidian and the synced devices own
  # the files afterwards. store symlinks are not an option for a writable vault,
  # and only the root vault's initialized .obsidian is seeded - sub-vaults, an
  # unconfigured (empty) .obsidian, and the rest of .obsidian (plugins, hotkeys,
  # graph) stay under Obsidian's own control.
  home.activation.obsidianVaultConfig = let
    declared = {
      "appearance.json" = builtins.toJSON {
        accentColor = "";
        theme = "system";
        cssTheme = "Minimal";
        textFontFamily = "";
        baseFontSize = 16;
        showViewHeader = true;
        showRibbon = false;
      };
      "app.json" = builtins.toJSON {};
      "core-plugins.json" = builtins.toJSON {
        file-explorer = true;
        global-search = true;
        switcher = false;
        graph = false;
        backlink = false;
        canvas = false;
        outgoing-link = false;
        tag-pane = false;
        properties = false;
        page-preview = false;
        daily-notes = false;
        templates = false;
        note-composer = false;
        command-palette = false;
        slash-command = false;
        editor-status = true;
        bookmarks = false;
        markdown-importer = false;
        zk-prefixer = false;
        random-note = false;
        outline = false;
        word-count = false;
        slides = false;
        audio-recorder = false;
        workspaces = false;
        file-recovery = true;
        publish = false;
        sync = false;
        webviewer = false;
        footnotes = false;
        bases = false;
      };
    };
    files =
      lib.mapAttrsToList (name: content: {
        inherit name;
        src = pkgs.writeText name content;
      })
      declared;
  in
    lib.hm.dag.entryAfter ["writeBoundary"] ''
      vault=/per/mnt/data/notes/.obsidian
      if [ -d "$vault" ] && [ -n "$(ls -A "$vault")" ]; then
        ${lib.concatMapStringsSep "\n" (f: ''[ -e "$vault/${f.name}" ] || install -m 0644 ${f.src} "$vault/${f.name}"'') files}
      fi
    '';

  # Basalt resolves vaults through Obsidian's desktop registry, so seed the
  # registry instead of relying on an interactive first run. The file is
  # host-local: the desktop's Obsidian config belongs to a different machine
  # and stays under Obsidian's control. tabs.sync = "read" keeps Basalt from
  # rewriting the vault's .obsidian/workspace.json, which Obsidian and the
  # synced devices also own.
  xdg.configFile."obsidian/obsidian.json".text = builtins.toJSON {
    vaults.notes = {
      path = config.modules.home.tui.vault.path;
      ts = 0;
      open = true;
    };
  };

  xdg.configFile."basalt/config.toml".text = ''
    [note_editor]
    vim_mode = true

    [tabs]
    sync = "read"

    [global]
    key_bindings = [
      { key = "<leader>e", command = "exec:nvim %note_path" },
    ]
  '';

  # Convenience links into the data pool (dpool, hosts/m920q/disko.nix) so the
  # canonical locations (/per/mnt/data/...) are reachable under the XDG names.
  # This profile is only imported by m920q, so the paths are safe here.
  # Out-of-store symlinks: HM must not copy the pool into the store.
  # ~/Downloads and ~/Pictures are deliberately local: Downloads are transient
  # and ~/Pictures/Screenshots is written by screenshot tooling (satty, grim).
  home.file = let
    mkDataLink = name: target: {
      "${name}".source = config.lib.file.mkOutOfStoreSymlink target;
    };
  in
    mkDataLink "Documents" "/per/mnt/data/documents"
    // mkDataLink "Music" "/per/mnt/data/media/music"
    // mkDataLink "Videos" "/per/mnt/data/media/movies";

  # XDG user directories point straight at the pool. This is the adapter that
  # decouples pool naming from what applications expect: xdg-user-dir, the GTK
  # file chooser and the desktop portals all read $XDG_CONFIG_HOME/user-dirs.dirs,
  # and a XDG_*_DIR value may be any absolute path -- it does not have to live
  # under $HOME. So the pool can use lowercase storage names while applications
  # still see their usual "Documents" / "Projects" labels.
  #
  # The home.file symlinks above stay: they cover applications that hardcode
  # $HOME/Documents instead of consulting XDG. Two mechanisms, one target.
  #
  # music/videos now point into the normalized media/ tree and match the
  # symlinks above one-for-one. pictures/download stay local: grim/satty write
  # ~/Pictures/Screenshots and Downloads is transient.
  xdg.userDirs = {
    enable = true;
    documents = "/per/mnt/data/documents";
    projects = "/per/mnt/data/projects";
    music = "/per/mnt/data/media/music";
    videos = "/per/mnt/data/media/movies";
    createDirectories = false;
    setSessionVariables = true;
  };
}
