{
  config,
  inputs,
  lib,
  pkgs,
  ...
}: let
  inherit (inputs.self.lib) personalInfo hosts user;

  # Single source for the GitHub token: the git credential helpers and the
  # nix.conf access token both read it.
  githubTokenPath = config.sops.secrets."github/token".path;

  githubCredentialHelper = "!f() { echo username=token; echo password=$(cat ${githubTokenPath}); }; f";

  # Generate per-host SSH config entries from the canonical host registry.
  #
  # A LAN entry carries ConnectTimeout: its RFC1918 address is unroutable off
  # the home network, and ssh otherwise waits for the TCP stack to give up, so
  # the bound is what lets a caller chain a tailnet fallback (the m920q fish
  # function on hp-probook-wsl) instead of hanging.
  #
  # Hosts that publish a tailnetIp also get a <name>-tail entry, dialled by IP:
  # that is the only route off the LAN, and an IP needs no client-side MagicDNS
  # wiring (which differs between bare metal and the WSL distro).
  hostSections = builtins.concatStringsSep "\n" (builtins.map (name: let
    h = hosts.${name};
    hostName =
      h.ip or name;

    lanEntry =
      ''
        Host ${name}
            HostName ${hostName}
            User ${user}
            IdentityFile ~/.ssh/id_ed25519
      ''
      + lib.optionalString (h ? ip) "    ConnectTimeout 3\n";

    tailEntry = lib.optionalString (h ? tailnetIp) ''
      Host ${name}-tail
          HostName ${h.tailnetIp}
          User ${user}
          IdentityFile ~/.ssh/id_ed25519
    '';
  in
    lanEntry + tailEntry) (builtins.attrNames hosts));
in {
  home = {
    # Base SSH config managed by Home Manager (declarative)
    file.".ssh/config.d/base.conf".text = ''
      ${lib.optionalString (config.tui.rex.enable || config.tui.rex.server.enable) ''
        # Rex's terminal type guard must precede the Host defaults so its
        # Match block wins when ssh runs inside a Rex terminal.
        Include ~/.ssh/config.d/rex.conf
      ''}
      # =============================================
      # Global Defaults
      # =============================================
      Host *
          ServerAliveInterval 60
          ServerAliveCountMax 3
          AddKeysToAgent yes
          IdentitiesOnly yes
          SendEnv COLORTERM

      # =============================================
      # Per-host entries (generated from lib/hosts.nix)
      # =============================================
      ${hostSections}

      # Optional private layer (private flake, see AGENTS.md): absent on every
      # host that does not evaluate it, and ssh ignores a missing literal
      # Include. Placed after the defaults so a private Host block cannot
      # silently override them everywhere.
      Include ~/.ssh/config.d/private.conf

      # Pixel 10a over the tailnet: sshd runs inside the nix-on-droid
      # environment (see droid/default.nix), listening on 8022, and the
      # MagicDNS short name resolves through 100.100.100.100.
      Host pixel
          HostName pixel-10a
          User nix-on-droid
          Port 8022
          IdentityFile ~/.ssh/id_ed25519

      # GitHub via ssh.github.com:443 (works through restrictive networks)
      Host github.com
          HostName ssh.github.com
          Port 443
          User git
          IdentityFile ~/.ssh/id_ed25519

    '';

    # The account guard comes first, then the package guard. Rex's account
    # guard records hosts that know xterm-rex; the package guard downgrades it
    # to xterm-256color everywhere else and defers once the account guard
    # exists.
    file.".ssh/config.d/rex.conf" = lib.mkIf (config.tui.rex.enable || config.tui.rex.server.enable) {
      text = ''
        Include ~/.config/rex/ssh_config
        Include ${config.programs.rex.package}/share/rex/ssh_config.d/50-rex.conf
      '';
    };

    packages = with pkgs; [
      inputs.self.packages.${pkgs.stdenv.hostPlatform.system}.lumen # Instant AI Git Commit message, Git changes summary from the CLI
      lazygit # A simple terminal UI for git commands
      serie # A rich git commit graph in your terminal, like magic
    ];

    # Context-aware VCS aliases are now in fish/functions/vcs-aliases.nix
    # gsearch remains here as a pure git command
    shellAliases = {
      # https://junegunn.github.io/fzf/releases/0.63.0/
      gsearch =
        "git ls-files | fzf --style full --scheme path "
        + "--border --padding 1,2 "
        + "--ghost 'Search git files...' "
        + "--border-label ' Git Files ' --input-label ' Query ' --header-label ' File Type ' "
        + "--footer-label ' Hashes ' "
        + "--preview 'BAT_THEME=gruvbox-dark fzf-preview.sh {}' "
        + "--bind 'result:bg-transform-list-label:"
        + "if [[ -z \$FZF_QUERY ]]; then "
        + "echo \" \$FZF_MATCH_COUNT items \"; "
        + "else "
        + "echo \" \$FZF_MATCH_COUNT matches for [\$FZF_QUERY] \"; "
        + "fi' "
        + "--bind 'focus:bg-transform-preview-label:[[ -n {} ]] && printf \" Previewing [%s] \" {}' "
        + "--bind 'focus:+bg-transform-header:[[ -n {} ]] && file --brief {}' "
        + "--bind 'focus:+bg-transform-footer:"
        + "if [[ -n {} ]]; then "
        + "echo \"MD5:    \$(md5sum < {} | cut -d\" \" -f1)\"; "
        + "echo \"SHA1:   \$(sha1sum < {} | cut -d\" \" -f1)\"; "
        + "echo \"SHA256: \$(sha256sum < {} | cut -d\" \" -f1)\"; "
        + "fi' "
        + "--bind 'ctrl-r:change-list-label( Reloading... )+reload(sleep 0.5; git ls-files)' "
        + "--color 'border:#aaaaaa,label:#cccccc' "
        + "--color 'preview-border:#9999cc,preview-label:#ccccff' "
        + "--color 'list-border:#669966,list-label:#99cc99' "
        + "--color 'input-border:#996666,input-label:#ffcccc' "
        + "--color 'header-border:#6699cc,header-label:#99ccff' "
        + "--color 'footer:#ccbbaa,footer-border:#cc9966,footer-label:#cc9966'";
    };
  };

  programs.git = {
    enable = true;
    # Optional private layer (private flake, see AGENTS.md): the include is
    # inert on hosts that do not evaluate it, because git ignores a missing
    # include target. Nothing under the work machines' configuration belongs
    # in this repository.
    includes = [
      {
        path = "~/.config/git/private.conf";
      }
    ];
    settings = {
      user = {
        inherit (personalInfo) name;
        email = "131732042+FelixSchausberger@users.noreply.github.com"; # https://help.github.com/articles/setting-your-email-in-git/
      };
      init.defaultBranch = "main";
      pull.rebase = true;
      # nvedit blocks until the message buffer closes (git waits for the edit)
      # and reuses the owning Neovim instance when git runs from a :terminal.
      core.editor = "${config.home.homeDirectory}/.local/bin/nvedit";
      safe.directory = "*";
      # Colocated jj repos (e.g. /per/etc/nixos) share this object database.
      # jj's commit visibility lives outside git refs, so auto-GC can prune
      # commits jj still considers live and corrupt operation-log history;
      # the jj docs recommend disabling it for colocated setups. Manual
      # `git gc` remains available when a repo truly needs repacking.
      gc.auto = 0;
      # Commit message template
      commit.template = "/per/etc/nixos/.gitmessage";
      # System-wide SSL certificate configuration for all HTTPS Git operations
      http.sslCAInfo = "${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt";
      # Corporate git configuration (work servers, their TLS exceptions and
      # identities) stays out of this repo entirely: it lives in the local
      # imperative layer on the machines that need it.
      "credential \"https://github.com\"".helper = githubCredentialHelper;
      "credential \"https://api.github.com\"".helper = githubCredentialHelper;
    };
  };

  programs.delta = {
    enable = true;
    enableGitIntegration = true;
  };

  # SSH config setup for hybrid declarative/imperative management
  # Create main config with Include directive to base config, allowing lazyssh to add entries
  home.activation.sshConfig = config.lib.dag.entryAfter ["writeBoundary"] ''
        ssh_config="$HOME/.ssh/config"
        ssh_config_dir="$HOME/.ssh/config.d"

        # Ensure config.d directory exists
        $DRY_RUN_CMD mkdir -p "$ssh_config_dir"
        $DRY_RUN_CMD chmod 700 "$ssh_config_dir"

        # Create main SSH config with Include directive if it doesn't exist or is a symlink
        # If it's a regular file, preserve it (lazyssh may have added entries)
        if [[ ! -f "$ssh_config" ]] || [[ -L "$ssh_config" ]]; then
          $DRY_RUN_CMD cat > "$ssh_config" <<'EOF'
    # Base configuration (managed by Home Manager)
    Include ~/.ssh/config.d/base.conf

    # Lazyssh-managed servers will be added below this line
    # All entries below are imperative and persisted via impermanence

    EOF
          $DRY_RUN_CMD chmod 600 "$ssh_config"
        elif ! grep -q "Include ~/.ssh/config.d/base.conf" "$ssh_config"; then
          # Prepend the Include directive to a config lazyssh already wrote
          $DRY_RUN_CMD cat > "$ssh_config.tmp" <<'EOF'
    # Base configuration (managed by Home Manager)
    Include ~/.ssh/config.d/base.conf

    EOF
          $DRY_RUN_CMD cat "$ssh_config" >> "$ssh_config.tmp"
          $DRY_RUN_CMD mv "$ssh_config.tmp" "$ssh_config"
          $DRY_RUN_CMD chmod 600 "$ssh_config"
        fi
  '';

  # User-level nix configuration for GitHub access token
  # Note: Cannot use xdg.configFile with sops secrets as the file content is only available at activation time
  # Using home.activation to read the secret file at runtime
  home.activation.nixConfig = config.lib.dag.entryAfter ["writeBoundary"] ''
    $DRY_RUN_CMD mkdir -p $HOME/.config/nix
    if [[ -f ${githubTokenPath} ]]; then
      token=$(cat ${githubTokenPath})
      echo "access-tokens = github.com=$token" > $HOME/.config/nix/nix.conf
    else
      echo "Warning: GitHub token file not found at ${githubTokenPath}" >&2
    fi
  '';

  sops.secrets = {
    "github/token" = {};
  };
}
