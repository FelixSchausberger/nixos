{
  config,
  inputs,
  lib,
  pkgs,
  ...
}: let
  inherit (inputs.self.lib) personalInfo defaults;
in {
  imports = [
    ../shells/fish/functions/jj.nix
  ];

  config = {
    home.packages = with pkgs;
      [
        gh # GitHub CLI — needed by jjpush for PR creation
        jjui # A TUI for Jujutsu VCS
        # lazyjj # Lazygit-style TUI for Jujutsu (commented out due to test failures)
      ]
      ++ [
        inputs.self.packages.${pkgs.stdenv.hostPlatform.system}.jj-lsp # Conflict resolution LSP for jj
        inputs.self.packages.${pkgs.stdenv.hostPlatform.system}.jjseat # Agent-seat workspace lifecycle
      ];

    programs.jujutsu = {
      enable = true;

      settings = {
        user = {
          inherit (personalInfo) name;
          email = "131732042+FelixSchausberger@users.noreply.github.com"; # https://help.github.com/articles/setting-your-email-in-git/
        };

        # Git-style short aliases for frequently used commands
        aliases = {
          st = ["status"];
          d = ["diff"];
          l = ["log"];
          n = ["new"];
          e = ["edit"];
          s = ["show"];
          b = ["bookmark"];
          pull = [
            "git"
            "fetch"
          ];
        };

        # Disable auto-advancing the main bookmark on local jj new/commit operations.
        # main must only advance via jj git fetch (i.e. after a PR merges on origin).
        # Allowing auto-advance was the root cause of local main drifting ahead of origin/main.
        experimental-advance-branches = {
          enabled-branches = [];
        };

        # Live workspaces must not rewrite each other's history: a rebase in one
        # workspace that touches another workspace's ancestry resurrects a hidden
        # commit it still uses, and the two diverge. jj's stock immutability
        # covers trunk and tags only, so the guard is expressed where jj enforces
        # it. The custom term is workspace-relative: outside `default` every
        # other working-copy commit and its ancestors are immutable; in `default`
        # it collapses to none(), which keeps feature-stack integration working
        # there. `only_if` is an idiom, not a conditional: a nonempty condition
        # reaches root(), whose descendants are all(), while an empty one yields
        # none(). Verified against jj-sensei's boundaries policy.
        revset-aliases = {
          "other_workspaces()" = "working_copies() ~ @";
          "not_default()" = "@ ~ default@";
          "only_if(condition, revisions)" = "revisions & descendants(ancestors(condition))";
          "immutable_heads()" = "builtin_immutable_heads() | only_if(not_default(), other_workspaces())";
        };
      };
    };

    # Reclaim jjseat seats daily. The script fetches, classifies against
    # main@origin, and removes only empty or absorbed seats with no live process
    # or recent session. It is the only workspace reclaimer now that the
    # ocws-gc timer is gone.
    systemd.user.services.jjseat-gc = {
      Unit = {
        Description = "Reclaim finished jjseat workspaces";
        ConditionPathIsDirectory = defaults.paths.nixosConfig;
      };
      Service = {
        Type = "oneshot";
        WorkingDirectory = defaults.paths.nixosConfig;
        ExecStart = "${inputs.self.packages.${pkgs.stdenv.hostPlatform.system}.jjseat}/bin/jjseat gc";
        Environment = ["RIP_GRAVEYARD=${config.ai-assistants.safeRm.graveyard.path}"];
      };
    };
    systemd.user.timers.jjseat-gc = {
      Install.WantedBy = ["timers.target"];
      Timer = {
        OnCalendar = "daily";
        Persistent = true;
      };
    };
  };
}
