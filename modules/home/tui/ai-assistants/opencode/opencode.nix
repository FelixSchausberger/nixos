{
  config,
  lib,
  pkgs,
  inputs,
  ...
}: let
  system = pkgs.stdenv.hostPlatform.system;

  # Single source for the harness: model, agent rules, permissions, formatters,
  # skills and quota policy.
  shared = import ./shared.nix {inherit config inputs lib pkgs;};

  # The canonical config root.
  configDir = "opencode";

  native = config.ai-assistants.opencode.native;

  # v6 has no enabled-providers allowlist: a provider with a detected login is
  # on unless `providers.off` names it. This is @slkiser/opencode-quota
  # 6.3.1's catalog (the version installed by the `@6` spec) minus the Go
  # subscription, so Zen and every other detected login stay off; a provider
  # added upstream defaults on until it is listed here.
  quotaOffProviders = [
    "anthropic"
    "copilot"
    "openai"
    "openrouter"
    "cursor"
    "alibaba-coding-plan"
    "alibaba-token-plan"
    "google-gemini-cli"
    "google-agy"
    "zai"
    "zhipu"
    "minimax-coding-plan"
    "minimax-china-coding-plan"
    "kimi-code-plan-global"
    "kimi-code-plan-cn"
    "deepseek"
    "xai"
    "xiaomi"
    "opencode"
    "custom"
  ];

  # programs.mcp.servers reshaped into the mcp.servers form (command array +
  # environment). File-backed env values become the {file:path} token OpenCode
  # substitutes at config load.
  mcpEnv = lib.mapAttrs (
    _: value:
      if lib.isAttrs value && value ? file
      then "{file:${value.file}}"
      else value
  );

  mcpServers =
    lib.mapAttrs (_name: server: {
      type = "local";
      command = [server.command] ++ (server.args or []);
      environment = mcpEnv (server.env or {});
    })
    config.programs.mcp.servers;

  # Skill directories are path entries. Assemble the repo + typst skills into
  # one directory so a single entry covers them all.
  combinedSkills = pkgs.runCommand "opencode-skills" {} (
    lib.concatStringsSep "\n" (
      ["mkdir -p $out"]
      ++ lib.mapAttrsToList (name: path: "ln -s ${path} $out/${name}") shared.sharedSkills
    )
  );

  opencodeConfig = {
    "$schema" = "https://opencode.ai/config.json";
    inherit (shared) agents model;
    # New sessions start as the read-only orchestrator in the primary; the
    # worker is selected explicitly for a seat. build and plan stay selectable.
    default_agent = "orchestrator";
    permissions = shared.permissionRules;
    # Local inference providers are not configured on this fleet; the stale
    # custom endpoint was still health-checked against 127.0.0.1:8000 every
    # 30 s. Deny the local provider IDs and Ollama Cloud so they disappear from
    # the catalog and stop probing.
    policies = [
      {
        action = "provider.use";
        resource = "custom";
        effect = "deny";
      }
      {
        action = "provider.use";
        resource = "vllm";
        effect = "deny";
      }
      {
        action = "provider.use";
        resource = "ollama";
        effect = "deny";
      }
      {
        action = "provider.use";
        resource = "ollama-cloud";
        effect = "deny";
      }
    ];
    formatter = shared.formatters;
    # Agent tool calls and the terminal run this shell, so they inherit the rm
    # shim (see agentShell below).
    shell = "${agentShell}/bin/bash";
    skills = [combinedSkills];
    # The Rex community MCP carries the Rex docs, changelog and beta Discord
    # discussions read-only. It is remote and OAuth-gated: the token lives in
    # the per-machine credential store, so each host runs
    # `opencode mcp auth superlogical` once (beta Discord membership required).
    mcp.servers =
      mcpServers
      // {
        superlogical = {
          type = "remote";
          url = "https://www.superlogical.com/rex/community-mcp";
        };
      };
    # Server-side package plugins. @slkiser/opencode-quota 6 peers
    # @opencode/plugin 2.0.28+ and renders its sidebar and status line; the
    # major is pinned so a future major cannot move the settings schema under
    # the declarative settings file. opencode-tokenscope-v2 is the TokenScope
    # port for this plugin API (upstream @ramtinj95 targets the older API) and
    # registers both the `tokenscope` tool and the /tokenscope command itself,
    # so no command file is deployed for it. The Rookery plugin is the source
    # package from the pinned flake; its server part registers the
    # delegate/send/cleanup tools and the same package carries the TUI part
    # that renders the owned active worker count in the prompt footer. The
    # fleet workflow plugin is a local server plugin loaded from its immutable
    # store directory; it prefixes /sessions titles with the session role
    # (o: / w:) and guards the first orchestrator prompt against a dirty or
    # stale primary checkout.
    plugins = [
      "@slkiser/opencode-quota@6"
      "@cheesecodestudio/opencode-tokenscope-v2"
      {
        package = "${inputs.rookery.packages.${system}.rookery-opencode}";
        options = {
          rookery = "${config.programs.rookery.finalPackage}/bin/rookery";
        };
      }
      {
        package = "${./workflow-plugin}";
        options = {jj = "${pkgs.jujutsu}/bin/jj";};
      }
    ];
  };

  # The terminal client owns a global cli.json, which only the client role
  # reads. Client-side plugins are referenced by absolute path and deliberately
  # sit outside the auto-discovered plugins/ directory so the server role never
  # loads them. The list holds only the Rex pane-claim bridge: the native TUI
  # paints its own pane title and reports its own resume command. OpenCode
  # reports program status natively over OSC 7501, so no local reporter is
  # installed; a second reporter would race the built-in one for the pane's
  # single program-status record.
  #
  # cli.json points at the immutable store directory instead of the deployed
  # ~/.config/opencode/rex-seat symlink: the native client's JS host rejects a
  # plugin whose entry resolves outside its directory's realpath, and a Home
  # Manager activation retargets that symlink while a TUI is still running.
  # The xdg.configFile entry remains for callers that read the canonical config
  # tree.
  rexSeatDir = "${./rex-seat}";
  cliConfig = {
    "$schema" = "https://opencode.ai/v2/cli.json";
    theme = {
      name = "stylix";
      mode = "dark";
    };
    # CLI-only plugins, loaded by the terminal client and never by the server
    # role. The status-line plugin was removed because its 1s heartbeat
    # re-render exhausts the opentui TextBuffer handle pool and freezes the
    # TUI. An A/B test with two
    # concurrent `-c` sessions (full config vs. quota surfaces off vs. no
    # status-line) crashed both status-line arms with "Failed to create
    # TextBuffer" ~4:14 after start while the arm without the plugin survived
    # the whole window, matching 19 historical crashes that all began with the
    # plugin's introduction in 1b6dda9. The render leak itself is upstream
    # (opentui #1493); until it is fixed the plugin must not come back.
    plugins = [
      # Records which Rex block shows each OpenCode session this TUI has shown,
      # so an external caller can recover REX_BLOCK from the session id. Empty
      # outside a Rex pane; a pane-claim bridge, not a writer marker.
      rexSeatDir
    ];
    diffs.wrap = "word";
    # Tabs are scoped per working directory, so only sessions opened in the
    # primary checkout share the vertical orchestrator strip; Rookery
    # workspaces keep their own strips. Each TUI claims only the sessions it
    # has shown, which keeps the pane-block claims pane-local.
    tabs = {
      mode = "on";
      scope = "cwd";
      layout = "vertical";
      indicators = "numbers";
    };
    # Tab selection stays on the native defaults (<leader>N or ctrl+N, with
    # <leader>0 or ctrl+0 for tab 10); ctrl+alt+digit collides with AltGr on the
    # German/EurKey layout. <leader>v toggles the strip and is unused in the
    # defaults.
    keybinds."session.tabs.toggle" = "<leader>v";
    prompt.hints = true;
    # Keep the question mark typeable: Rex forwards it to the TUI, and the
    # OpenCode help stays on the command palette instead of a bare ? binding.
    # The footer already carries context tokens and percentage, the quota bar,
    # the model and the cwd, and the pane title names the session; the sidebar's
    # remaining block is the MCP list, which `/mcps` still opens. Hiding it
    # returns a full column to the transcript.
    session = {
      sidebar = "hide";
      scrollbar = true;
      thinking = "hide";
      grouping = "auto";
      # Quiet hides tool and thought work; <leader>d reveals it so long
      # transcripts stay prose-first.
      verbosity = "low";
      submit_scroll = "bottom";
      new_location = "inherit";
    };
    # Native attention: system notifications plus sound for
    # permission/question/error/done events. Per-event enablement is not
    # configurable; notifications fire only when the terminal is unfocused,
    # while sounds play regardless of focus.
    attention = {
      notifications = true;
      sound = true;
    };
    animations = true;
  };

  # The shell opencode uses for agent tool calls. It must be one that resolves
  # `rm` to the graveyard shim, which the fleet's shell functions cannot do:
  # modules/home/shells defines `rm` as an interactive-only convenience that
  # falls back to the real rm whenever it is not interactive, precisely so it
  # never breaks automation. The shim therefore has to be on PATH instead, and
  # only a shell we own can put it there for tool calls alone.
  #
  # Tool shells inherit the login environment, not the shared server's, so on
  # hosts with a configured dev shell the wrapper loads it per call. The shim
  # must stay ahead of the dev shell's PATH, so the shell that prepends it runs
  # *inside* the direnv environment. The check falls back to the plain login
  # environment when the flake is broken.
  #
  # Named `bash`: opencode inspects the shell name to choose its command
  # dialect, and discovering the fleet's login shell already selects bash.
  devShellDir = config.ai-assistants.opencode.sharedServer.devShell;

  toolShell = pkgs.writeTextFile {
    name = "opencode-tool-shell";
    executable = true;
    destination = "/bin/bash";
    text = ''
      #!${pkgs.bash}/bin/bash
      # The direnv wrappers set CI=1 for the dev-shell load so its shellHook
      # skips the interactive prek hook install; agent commands must not
      # inherit it.
      unset CI
      exec ${pkgs.coreutils}/bin/env PATH="${config.ai-assistants.safeRm.package}/bin:$PATH" ${pkgs.bash}/bin/bash "$@"
    '';
  };

  agentShell =
    if devShellDir == null
    then toolShell
    else
      pkgs.writeTextFile {
        name = "opencode-agent-shell";
        executable = true;
        destination = "/bin/bash";
        text = ''
          #!${pkgs.bash}/bin/bash
          if CI=1 ${pkgs.direnv}/bin/direnv exec ${lib.escapeShellArg devShellDir} ${pkgs.coreutils}/bin/true 2>/dev/null; then
            exec ${pkgs.coreutils}/bin/env CI=1 ${pkgs.direnv}/bin/direnv exec ${lib.escapeShellArg devShellDir} ${toolShell}/bin/bash "$@"
          fi
          exec ${toolShell}/bin/bash "$@"
        '';
      };

  # The shared native client. It attaches to the systemd server and uses the
  # prod channel, so all clients share one session store and one tab store. The
  # environment bridge is only what the JS host needs: no private server, no
  # database override.
  #
  # GITHUB_TOKEN is unset defensively: opencode synthesizes a github-copilot
  # provider from that variable, which the Copilot API rejects for the fleet's
  # PAT; the company tool is reserved for IntelliJ/CLI. The login shell exports
  # the PAT as GH_UPDATE_TOKEN instead, and gh authenticates through hosts.yml,
  # so nothing in this tree needs GITHUB_TOKEN - the unset still covers values
  # inherited from ssh sessions, CI or a manual export.
  #
  # PATH carries the rip-backed rm shim and RIP_GRAVEYARD pins the graveyard
  # (modules/home/tui/ai-assistants/safe-rm.nix). It reaches this process and
  # anything it spawns directly, but NOT agent tool calls: opencode builds the
  # tool shell's PATH from the login shell environment, so a prefix here is
  # invisible to them. agentShell above is what covers the tools.
  #
  # A running native client keeps the plugin sources it loaded until restart;
  # cli.json references immutable store directories, so a deploy that changes
  # a plugin does not retarget a plugin symlink under a live TUI.
  #
  # A shared client is only safe once the registered server is at least as new
  # as the bundled one. The client replaces a registered service it did not
  # start when that service is older, and the unit's Restart=always then fights
  # the replacement, so this wrapper refuses instead of silently bumping the
  # server. It stays as a guard against a stale registration after the server
  # is bumped.
  #
  # OPENCODE_CLIENT_PID is the TUI's own PID: the JS host passes only an
  # allowlisted environment to plugins (OPENCODE_* included, REX_BLOCK and
  # ZELLIJ_* excluded), and exec keeps the PID, so the host's parent is the
  # process the user sees. The plugins read the pane's block from
  # OPENCODE_REX_BLOCK and fall back to the client's environ through /proc.
  nativeWrapperScript = pkgs.writeShellScript "opencode-native-wrapper" ''
    bundled="$(${pkgs.coreutils}/bin/cat ${native.package}/lib/opencode-native/opencode.version)"
    state="''${XDG_STATE_HOME:-$HOME/.local/state}/opencode"
    for file in "$state"/service*.json; do
      [ -f "$file" ] || continue
      version="$(${pkgs.jq}/bin/jq -r '.version // empty' "$file" 2>/dev/null)" || continue
      pid="$(${pkgs.jq}/bin/jq -r '.pid // empty' "$file" 2>/dev/null)" || continue
      if [ -z "$version" ] || [ -z "$pid" ] || [ ! -d "/proc/$pid" ]; then continue; fi
      oldest="$(printf '%s\n%s\n' "$bundled" "$version" | ${pkgs.coreutils}/bin/sort -V | ${pkgs.coreutils}/bin/head -n 1)"
      if [ "$version" != "$bundled" ] && [ "$oldest" = "$version" ]; then
        printf 'opencode-native: %s registers server %s, older than the bundled %s\n' "$file" "$version" "$bundled" >&2
        printf 'It would stop that server and start its own; the unit would restart it and fight.\n' >&2
        printf 'Bump the shared server first (pkgs/opencode-native).\n' >&2
        exit 1
      fi
    done
    export OPENCODE_CLIENT_KIND=native
    export OPENCODE_CLIENT_PID=$$
    export OPENCODE_REX_BLOCK="''${REX_BLOCK-}"
    export OPENCODE_CLI_NAME=opencode-native
    export OPENCODE_TUI_CHANNEL=prod
    export RIP_GRAVEYARD="${config.ai-assistants.safeRm.graveyard.path}"
    export PATH="${config.ai-assistants.safeRm.package}/bin:''${PATH-}"
    unset GITHUB_TOKEN
    # An inherited OPENCODE_DB would redirect the client to a different
    # session store; the shared client always uses the default one.
    unset OPENCODE_DB
    exec -a opencode-native ${native.package}/bin/opencode-native "$@"
  '';

  # `opencode` is the shared native client; `opencode-native` stays as an alias
  # so the Rex resume rule and explicit invocations keep working. Both names
  # share one script and one environment bridge, and the package owns only
  # these two bin entries.
  opencode = pkgs.runCommand "opencode" {} ''
    mkdir -p $out/bin
    ln -s ${nativeWrapperScript} $out/bin/opencode
    ln -s ${nativeWrapperScript} $out/bin/opencode-native
  '';
in {
  options.ai-assistants.opencode = {
    package = lib.mkOption {
      type = lib.types.package;
      readOnly = true;
      description = "Shared native client package exposing opencode and opencode-native with the fleet config root, graveyard path and rm shim applied";
    };

    native = {
      package = lib.mkOption {
        type = lib.types.package;
        default = inputs.self.packages.${system}.opencode-native;
        description = "Native OpenCode client package whose bundled server the wrapper uses";
      };
    };

    sharedServer.devShell = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = ''
        Directory whose direnv environment wraps the agent tool shell. Tool
        shells load it per call because opencode builds their environment from
        the login shell, not the server's. A failed load falls back to the
        plain login environment. The shared server itself does not load it.
      '';
    };
  };

  config = {
    ai-assistants.opencode.package = opencode;

    home.packages = [opencode];

    # The shared server every client attaches to. `serve --service` registers
    # itself as the user's background service, so the TUI, `oc` and the nixvim
    # integration discover this exact URL and password instead of auto-starting
    # a second server on a random port. Only the loopback bind and the fixed
    # port are pinned here, for the Tailscale Serve target in
    # modules/system/homelab/opencode-web.nix. PATH must stay resolvable under
    # systemd because the server hands its environment to every bash tool it
    # runs; the wrapper prefixes the rm shim onto it.
    systemd.user.services.opencode-web = {
      Unit = {
        Description = "OpenCode shared server (API and web UI)";
        After = ["network.target"];
      };
      Service = {
        # The direct server command. The dev shell is not loaded here; agent
        # tool shells load it per call through agentShell.
        ExecStart = "${opencode}/bin/opencode serve --service --hostname 127.0.0.1 --port ${toString shared.webPort}";
        Environment = [
          "PATH=${config.home.profileDirectory}/bin:/run/wrappers/bin:/run/current-system/sw/bin"
        ];
        Restart = "always";
        RestartSec = 5;
        # Tool shells run `nix build` inside this unit, and the kernel OOM
        # killer prefers those children (oom_score_adj=200). The default
        # OOMPolicy=stop turns any such kill into a full service stop, aborting
        # every session's tools; the server itself is not the victim. Keep it
        # running so the tool reports the failed command instead.
        OOMPolicy = "continue";
        # Explicit because the live value was not described by this tree: the
        # kernel log shows every victim in this unit carrying oom_score_adj 200
        # (server and `nix` children alike) while nothing here set it. Keeping
        # the fleet the kernel's first choice is deliberate - a 19-23 GB
        # evaluation inside a tool dies before the homelab services behind it -
        # and OOMPolicy above keeps that kill from stopping the unit. Moving the
        # score to the children only would need each tool shell to raise its own
        # score, which nothing does.
        OOMScoreAdjust = 200;
        # sd-switch stops the unit with SIGTERM on every activation and the
        # process can exit 130 if it handles SIGINT; acknowledge both so a
        # planned stop is not logged as a failed unit.
        SuccessExitStatus = ["130" "143"];
      };
      Install.WantedBy = ["default.target"];
    };

    xdg.configFile = {
      "${configDir}/opencode.jsonc".text = builtins.toJSON opencodeConfig;
      "${configDir}/cli.json".text = builtins.toJSON cliConfig;
      "${configDir}/AGENTS.md".text = shared.combinedRules;
      "${configDir}/agents/code-simplifier.md".text = shared.codeSimplifierAgent;
      # The orchestrator is the read-only primary; the worker is the only
      # writer in a Rookery workspace. The reviewer and design-auditor are
      # read-only subagents; only the orchestrator may delegate, and only to
      # design-auditor. Markdown agents are auto-discovered, so they are not
      # duplicated in the opencodeConfig.agents attrset.
      "${configDir}/agents/orchestrator.md".source = ./agents/orchestrator.md;
      "${configDir}/agents/worker.md".source = ./agents/worker.md;
      "${configDir}/agents/reviewer.md".source = ./agents/reviewer.md;
      "${configDir}/agents/design-auditor.md".source = ./agents/design-auditor.md;
      "${configDir}/commands/review.md".source = ./commands/review.md;
      "${configDir}/commands/walkthrough.md".source = ./commands/walkthrough.md;
      # V2 custom theme: transparent canvas so the Rex glass shows through,
      # opaque Catppuccin Mocha raised surfaces for readable panels and
      # dialogs; theme.mode = dark in cli.json pins the single dark palette.
      "${configDir}/themes/stylix.json".source = ./themes/stylix.json;
      # TokenScope reads this from the canonical $XDG_CONFIG_HOME/opencode
      # rather than the plugin host, so declaring it here keeps the fleet's
      # flags explicit instead of inheriting the plugin's defaults. The schema
      # is partial: unlisted keys fall back to the plugin's own defaults.
      "${configDir}/tokenscope-config.json".text = builtins.toJSON {
        enableContextBreakdown = true;
        enableToolSchemaEstimation = true;
        enableCacheEfficiency = true;
        enableSubagentAnalysis = true;
        enableDetailedSubagentCostBreakdown = false;
        enableSkillAnalysis = true;
      };
      # Quota policy from shared.nix, scoped to the Go subscription. The Zen
      # gateway (provider id `opencode`, synonym `opencode-zen`) is listed off
      # deliberately: only free models are used there, and neither the quota
      # plugin nor the Console billing API exposes a free-tier usage
      # percentage - only balance, spend and a budget percent that needs a
      # USD monthly limit. A balance row is useless when nothing is planned to
      # be spent, so Zen stays off. The list is merged rather than reassigning
      # `providers` so other provider settings from shared.nix survive.
      "${configDir}/opencode-quota/settings.jsonc".text = builtins.toJSON (
        lib.recursiveUpdate shared.quotaSettings {
          providers.off = quotaOffProviders;
        }
      );
      "${configDir}/rex-seat".source = ./rex-seat;
    };
  };
}
