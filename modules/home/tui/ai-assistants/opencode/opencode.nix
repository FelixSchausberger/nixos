{
  config,
  lib,
  pkgs,
  inputs,
  ...
}: let
  system = pkgs.stdenv.hostPlatform.system;

  # Single source for the harness: model, agent rules, permissions, formatters,
  # skills and quota policy. shared.nix is V2-native, so there is no second
  # renderer to keep in sync.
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

  # programs.mcp.servers reshaped into V2's mcp.servers form (command array +
  # environment). File-backed env values become the {file:path} token V2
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

  # V2 takes skill directories as path entries. Assemble the repo + typst skills
  # into one directory so a single entry covers them all.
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
    # @opencode/plugin 2.0.28+ and renders its sidebar and status line through
    # the V2 API; the major is pinned so a future major cannot move the
    # settings schema under the declarative settings file.
    # opencode-tokenscope-v2 is the V2 port of TokenScope - the upstream
    # @ramtinj95 package is V1-only - and registers both the `tokenscope` tool
    # and the /tokenscope command itself, so no command file is deployed for
    # it. The Zellij indicator is a CLI plugin and lives in cli.json instead.
    plugins = [
      "@slkiser/opencode-quota@6"
      "@cheesecodestudio/opencode-tokenscope-v2"
    ];
  };

  # The terminal client owns a global cli.json, which only the client role
  # reads. Client-side plugins are referenced by absolute path and deliberately
  # sit outside the auto-discovered plugins/ directory so the server role never
  # loads them: the indicator paints the pane title and the seat claim renames
  # the workspace its own TUI runs in. OpenCode 2.5 reports program status
  # natively over OSC 7501, so no local bridge is installed; a second reporter
  # would race the built-in one for the pane's single program-status record.
  indicatorDir = "${config.xdg.configHome}/${configDir}/indicator-v2";
  seatTitleDir = "${config.xdg.configHome}/${configDir}/seat-title";
  rexSeatDir = "${config.xdg.configHome}/${configDir}/rex-seat";
  seatWorkersDir = "${config.xdg.configHome}/${configDir}/seat-workers";
  seatOrchestratorDir = "${config.xdg.configHome}/${configDir}/seat-orchestrator";
  osc7577Dir = "${config.xdg.configHome}/${configDir}/osc7577";
  workmuxStatusDir = "${config.xdg.configHome}/${configDir}/workmux-status";
  osc7577Package = inputs.self.packages.${system}.opencode-osc7577;
  cliConfig = {
    "$schema" = "https://opencode.ai/v2/cli.json";
    theme.name = "stylix";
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
    plugins =
      [
        indicatorDir
        # Claims a jjseat once OpenCode names the root session. It runs
        # `jjseat title`, which renames the workspace, its description and
        # the Rex window in one guarded step; inert outside a Rex pane.
        seatTitleDir
        # Records the TUI's live claims for jjseat's one-writer guard. It
        # writes an empty claim outside a Rex pane, so a plain TUI still holds
        # the seat.
        rexSeatDir
        # Lists the workers this orchestrator owns, plus manual ones, and
        # opens the selected one in a floating popup on demand. Workers run in
        # the background; no event opens a view.
        seatWorkersDir
        # Opens a new orchestrator conversation as a tab at the primary on
        # ctrl+alt+n. Workers come from that conversation, not this key.
        seatOrchestratorDir
        # Reports pane-local status to workmux; inert outside a workmux pane.
        workmuxStatusDir
      ]
      # OpenCode reports its displayed session over OSC 7577 so Rex can reopen
      # it after a server restart. Inert without OSC7577_TOKEN, which only a
      # Rex pane sets.
      ++ lib.optionals (config.tui.rex.enable || config.tui.rex.server.enable) [
        osc7577Dir
      ];
    diffs.wrap = "word";
    # The tab store is shared across Rex panes so the vertical strip keeps
    # every conversation visible; each TUI claims only the sessions it has
    # shown, which keeps the one-writer claims pane-local.
    tabs = {
      mode = "on";
      scope = "global";
      layout = "vertical";
      indicators = "status";
    };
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

  # The native client still reads the global cli.json, so the whole difference
  # is this overlay: it deep-merges over the file through
  # OPENCODE_CLI_CONFIG_CONTENT and arrays replace. The Zellij pane indicator
  # and the OSC 7577 plugin are dropped because the native TUI paints its own
  # title, reports its own resume command, and its JS host filters ZELLIJ_* and
  # OSC7577_TOKEN out of the plugin environment.
  nativeCli = {
    plugins = [
      seatTitleDir
      rexSeatDir
      seatWorkersDir
      seatOrchestratorDir
      workmuxStatusDir
    ];
  };
  nativeCliFile = pkgs.writeText "opencode-native-cli.json" (builtins.toJSON nativeCli);

  # The upstream flake ships one launcher that resolves its `.opencode-wrapped`
  # payload from its own store directory, so it must be exec'd by absolute path.
  # Both process families - the TUI and the shared systemd server - run through
  # this script.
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
  # invisible to them. agentShell below is what covers the tools.
  # Upstream regenerates nix/hashes.json from its dev branch, and the v2.5.1
  # tag still carries a value that predates the release's dependency changes,
  # so the fixed-output node_modules derivation rejects the tree bun produces
  # from the tag's own lockfile. Pin the hash the build reports for this source
  # with the flake's rev-pinned nixpkgs; both sides are pinned, so the value
  # cannot drift.
  opencodeUpstream = inputs.opencode-v2.packages.${system}.opencode;
  opencodePackage = opencodeUpstream.override {
    node_modules = opencodeUpstream.node_modules.override (
      lib.optionalAttrs (system == "x86_64-linux") {
        hash = "sha256-DnYqeOBQPbAoC2X6xAHTzvKLSrX3ns3y6Asi9fpJAu8=";
      }
    );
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

  # The shared server is systemd-managed and can be restarted by a deploy or a
  # crash while clients are starting. The TUI's own probe waits only 15 s, then
  # treats the starting service as unresponsive, stops it and starts a competing
  # `serve --service`; fifteen restored panes doing that at once left
  # conversations dead after the 2026-12-02 reboot. Interactive starts wait for
  # the unit to answer the same health endpoint the client probes before handing
  # over. Management subcommands keep their behaviour, and explicit
  # --standalone/--server runs never touch the shared service.
  launcher = pkgs.writeShellScript "opencode-launcher" ''
    case "''${1-}" in
      "" | --session | -s | --continue | -c | --prompt | run | mini)
        case " $* " in
          *" --standalone "* | *" --server "* | *" --server="*) ;;
          *)
            stateFile="''${XDG_STATE_HOME:-$HOME/.local/state}/opencode/service-prod.json"
            deadline=$((SECONDS + 90))
            while [ "$SECONDS" -lt "$deadline" ]; do
              case "$(${pkgs.systemd}/bin/systemctl --user show -p ActiveState --value opencode-web.service 2>/dev/null || true)" in
                active | activating | reloading | deactivating) ;;
                *) break ;;
              esac
              if [ -r "$stateFile" ]; then
                url="$(${pkgs.jq}/bin/jq -r '.url // empty' "$stateFile" 2>/dev/null || true)"
                password="$(${pkgs.jq}/bin/jq -r '.password // empty' "$stateFile" 2>/dev/null || true)"
                if [ -n "$url" ] && [ -n "$password" ] &&
                  [ "$(${pkgs.curl}/bin/curl --silent --output /dev/null --write-out '%{http_code}' --max-time 2 --user "opencode:$password" "$url/api/info" 2>/dev/null || true)" = 200 ]; then
                  break
                fi
              fi
              ${pkgs.coreutils}/bin/sleep 1
            done
            ;;
        esac
        ;;
    esac

    exec env -u GITHUB_TOKEN -u OPENCODE_DB \
      RIP_GRAVEYARD="${config.ai-assistants.safeRm.graveyard.path}" \
      PATH="${config.ai-assistants.safeRm.package}/bin:$PATH" \
      ${opencodePackage}/bin/opencode2 "$@"
  '';

  # The shared native client. It attaches to the systemd server like opencode2
  # and uses the prod channel, so both clients share one session store and one
  # tab store. The environment bridge is only what the JS host needs: no private
  # server, no database override.
  #
  # A running native client must be restarted after a deploy that changes
  # plugin sources: its JS host resolves the plugin directory and the TUI entry
  # separately, so a live reload during the home-manager symlink swap can fail
  # the plugin as "outside the plugin's directory" and leave it failed until
  # the next restart.
  #
  # A shared client is only safe once the registered server is at least as new
  # as the bundled one. The client replaces a registered service it did not
  # start when that service is older, and the unit's Restart=always then fights
  # the replacement, so this wrapper refuses instead of silently bumping the
  # server the TypeScript client uses. It stays as a guard against a stale
  # registration after the server is bumped.
  #
  # OPENCODE_CLIENT_PID is the TUI's own PID: the JS host passes only an
  # allowlisted environment to plugins (OPENCODE_* included, REX_BLOCK and
  # ZELLIJ_* excluded), and exec keeps the PID, so the host's parent is the
  # process the user sees. The plugins read the pane's block from
  # OPENCODE_REX_BLOCK and fall back to the client's environ through /proc.
  nativeSharedWrapper = pkgs.writeShellScriptBin "opencode-native" ''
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
        printf 'Bump the shared server first (opencode-v2 input), or use opencode-native-trial.\n' >&2
        exit 1
      fi
    done
    export OPENCODE_CLIENT_KIND=native
    export OPENCODE_CLIENT_PID=$$
    export OPENCODE_REX_BLOCK="''${REX_BLOCK-}"
    export OPENCODE_CLI_NAME=opencode-native
    export OPENCODE_TUI_CHANNEL=prod
    export OPENCODE_CLI_CONFIG_CONTENT="$(${pkgs.coreutils}/bin/cat ${nativeCliFile})"
    export RIP_GRAVEYARD="${config.ai-assistants.safeRm.graveyard.path}"
    export PATH="${config.ai-assistants.safeRm.package}/bin:''${PATH-}"
    unset GITHUB_TOKEN
    # A shell previously used by the isolated trial exports OPENCODE_DB;
    # jjseat reads it verbatim, so the shared client must not inherit it.
    unset OPENCODE_DB
    exec -a opencode-native ${native.package}/bin/opencode-native "$@"
  '';

  # The isolated trial client: its own server, database and storage channel, so
  # it can run beside the deployed server without touching it. It reports its
  # own name, so Rex has no resume rule for it; a trial is started by hand.
  # `--standalone` is injected for client starts only: management subcommands
  # reject it, and help and version never start a client.
  nativeTrialWrapper = pkgs.writeShellScriptBin "opencode-native-trial" ''
    export OPENCODE_CLIENT_KIND=native
    export OPENCODE_CLIENT_PID=$$
    export OPENCODE_REX_BLOCK="''${REX_BLOCK-}"
    export OPENCODE_CLI_NAME=opencode-native-trial
    export OPENCODE_TUI_CHANNEL=native-preview
    export OPENCODE_DB=native-preview.db
    export OPENCODE_CLI_CONFIG_CONTENT="$(${pkgs.coreutils}/bin/cat ${nativeCliFile})"
    export RIP_GRAVEYARD="${config.ai-assistants.safeRm.graveyard.path}"
    export PATH="${config.ai-assistants.safeRm.package}/bin:''${PATH-}"
    unset GITHUB_TOKEN
    start=0
    case "''${1-}" in
      -h | --help | -v | --version | --completions) ;;
      "" | -*) start=1 ;;
      run | mini) start=1 ;;
      *) if [ -d "''${1-}" ]; then start=1; fi ;;
    esac
    if [ "$start" = 1 ]; then
      case " $* " in
        *" --standalone "* | *" --server "* | *" --server="*) ;;
        *) set -- --standalone "$@" ;;
      esac
    fi
    exec -a opencode-native-trial ${native.package}/bin/opencode-native "$@"
  '';

  # Both entry points resolve to the same launcher. Upstream builds `opencode`
  # and symlinks `opencode2` at it; the distinction is kept only because `oc`
  # and muscle memory use `opencode2` while the nixvim integration and other
  # tools invoke `opencode`.
  opencode = pkgs.runCommand "opencode" {} ''
    mkdir -p $out/bin
    ln -s ${launcher} $out/bin/opencode
    ln -s ${launcher} $out/bin/opencode2
  '';

  # The shared server runs MCP/LSP and file snapshots; its own processes use the
  # profile and system PATH, which already carry nixd, jj, git, nix and the
  # formatters. The dev shell is only needed by agent tool shells, where
  # agentShell loads it per call.
  sharedServerExec = "${opencode}/bin/opencode2 serve --service --hostname 127.0.0.1 --port ${toString shared.webPort}";
in {
  options.ai-assistants.opencode = {
    package = lib.mkOption {
      type = lib.types.package;
      readOnly = true;
      description = "Launcher package exposing opencode and opencode2 with the fleet config root, graveyard path and rm shim applied";
    };

    native = {
      enable = lib.mkEnableOption "the native OpenCode client beside the TypeScript one, as the shared client and an isolated trial";

      package = lib.mkOption {
        type = lib.types.package;
        default = inputs.self.packages.${system}.opencode-native;
        description = "Native OpenCode client package whose bundled server the wrappers use";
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

    home.packages =
      [opencode]
      ++ lib.optionals native.enable [nativeSharedWrapper nativeTrialWrapper];

    # The shared server every client attaches to. `serve --service` registers
    # itself as the user's background service, so the TUI, `oc` and the nixvim
    # integration discover this exact URL and password instead of auto-starting
    # a second server on a random port. Only the loopback bind and the fixed
    # port are pinned here, for the Tailscale Serve target in
    # modules/system/homelab/opencode-web.nix. PATH must stay resolvable under
    # systemd because the server hands its environment to every bash tool it
    # runs; the launcher prefixes the rm shim onto it.
    systemd.user.services.opencode-web = {
      Unit = {
        Description = "OpenCode shared server (API and web UI)";
        After = ["network.target"];
      };
      Service = {
        # The direct server command. The dev shell is not loaded here; agent
        # tool shells load it per call through agentShell.
        ExecStart = sharedServerExec;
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
      "${configDir}/native-cli.json" = lib.mkIf native.enable {source = nativeCliFile;};
      "${configDir}/AGENTS.md".text = shared.combinedRules;
      "${configDir}/agents/code-simplifier.md".text = shared.codeSimplifierAgent;
      # The orchestrator is the read-only primary; the worker is the only
      # writer in a seat. The reviewer is a read-only subagent. Markdown agents
      # are auto-discovered, so they are not duplicated in the
      # opencodeConfig.agents attrset.
      "${configDir}/agents/orchestrator.md".source = ./agents/orchestrator.md;
      "${configDir}/agents/worker.md".source = ./agents/worker.md;
      "${configDir}/agents/reviewer.md".source = ./agents/reviewer.md;
      "${configDir}/commands/review.md".source = ./commands/review.md;
      "${configDir}/commands/done.md".source = ./commands/done.md;
      "${configDir}/commands/walkthrough.md".source = ./commands/walkthrough.md;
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
      "${configDir}/indicator-v2".source = ./zellij-indicator-v2;
      "${configDir}/seat-title".source = ./seat-title;
      "${configDir}/rex-seat".source = ./rex-seat;
      "${configDir}/seat-workers".source = ./seat-workers;
      "${configDir}/seat-orchestrator".source = ./seat-orchestrator;
      "${configDir}/osc7577".source = "${osc7577Package}/share/opencode-osc7577";
    };
  };
}
