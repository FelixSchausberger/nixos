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
  shared = import ./shared.nix {inherit config lib pkgs;};

  # The canonical config root.
  configDir = "opencode";

  # v6 has no enabled-providers allowlist: a provider with a detected login is
  # on unless `providers.off` names it. This is @slkiser/opencode-quota
  # 6.2.2's catalog minus the Go subscription, so Zen and every other detected
  # login stay off; a provider added upstream defaults on until it is listed
  # here.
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
      # Rexume's stub tells the agent to run `rexume skill show`, so the guide
      # always comes from the installed binary. It stays in this store
      # directory because the daemon rewrites ~/.agents/skills/rexume after
      # `rexume install`, which this host never runs.
      ++ lib.optionals (config.tui.rexume.enable or false) [
        "ln -s ${config.tui.rexume.package}/share/rexume/skills/rexume $out/rexume"
      ]
    )
  );

  opencodeConfig = {
    "$schema" = "https://opencode.ai/config.json";
    inherit (shared) agents model;
    # New sessions start as the orchestrator; build and plan stay selectable.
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
  # loads them: the indicator paints the pane title, the seat claim renames the
  # workspace its own TUI runs in, and the OSC bridge reports the displayed
  # session's state to the pane's tty for any Program Status Protocol consumer.
  indicatorDir = "${config.xdg.configHome}/${configDir}/indicator-v2";
  seatDir = "${config.xdg.configHome}/${configDir}/rookery-seat";
  osc7501Dir = "${config.xdg.configHome}/${configDir}/osc7501";
  seatTitleDir = "${config.xdg.configHome}/${configDir}/seat-title";
  rexSeatDir = "${config.xdg.configHome}/${configDir}/rex-seat";
  osc7577Dir = "${config.xdg.configHome}/${configDir}/osc7577";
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
        seatDir
        osc7501Dir
        # Claims a jjseat once OpenCode names the root session. It runs
        # `jjseat title`, which renames the workspace, its description and
        # the Rex window in one guarded step; inert outside a Rex pane.
        seatTitleDir
      ]
      # Rexume's TUI plugin records the conversation shown in a Rex pane, which
      # the daemon maps back to the pane for task rounds. It must stay
      # client-side: the shared server loads the auto-discovered plugins/
      # directory too, and the plugin's UI imports are not a server role.
      # rex-seat rides along: it writes the pane a session is shown in, which
      # is the REX_BLOCK the shared server's tool shells cannot see.
      ++ lib.optionals (config.tui.rexume.enable or false) [
        config.tui.rexume.pluginDirectory
        rexSeatDir
      ]
      # OpenCode reports its displayed session over OSC 7577 so Rex can reopen
      # it after a server restart. Inert without OSC7577_TOKEN, which only a
      # Rex pane sets.
      ++ lib.optionals (config.tui.rex.enable || config.tui.rex.server.enable) [
        osc7577Dir
      ]
      # herdr's opencode lifecycle integration, vendored by the herdr module
      # (option tui.herdr.opencodeIntegration). Upstream registers the V2
      # integration as this directory path in cli.json; here it resolves
      # against the rendered config root. Never ship the auto-discovered
      # server-side herdr plugin alongside it: pane-local TUI reporting must
      # remain the only state reporter (herdr integration docs).
      ++ lib.optionals
      (
        config.tui.herdr.opencodeIntegration.enable or false
      )
      ["./herdr-opencode"];
    diffs.wrap = "word";
    # One tab strip per client, labelled with each session's status. The
    # handrail runs inside Rex, so the strip is the seat overview next to
    # jjui; herdr's auto mode would hide it in the fallback surface.
    tabs = {
      mode = "on";
      scope = "global";
      layout = "vertical";
      indicators = "status";
    };
    prompt.hints = true;
    # The default is none; `?` does not collide with the diff viewer's own
    # help binding because that binding is context-specific.
    keybinds."help.show" = "?";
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
  # Upstream regenerates nix/hashes.json from its dev branch, and the v2.5.0
  # tag still carries the 2026-11-24 value, which predates the release's
  # dependency changes, so the fixed-output node_modules derivation rejects the
  # tree bun produces from the tag's own lockfile. Pin the hash the build
  # reports for this source with the flake's rev-pinned nixpkgs; both sides are
  # pinned, so the value cannot drift.
  opencodeUpstream = inputs.opencode-v2.packages.${system}.opencode;
  opencodePackage = opencodeUpstream.override {
    node_modules = opencodeUpstream.node_modules.override (
      lib.optionalAttrs (system == "x86_64-linux") {
        hash = "sha256-a/ywqCM2zDe9l/otOtD+sap5uxYa3DjOotpPiZeEXp4=";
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

    exec env -u GITHUB_TOKEN \
      RIP_GRAVEYARD="${config.ai-assistants.safeRm.graveyard.path}" \
      PATH="${config.ai-assistants.safeRm.package}/bin:$PATH" \
      ${opencodePackage}/bin/opencode2 "$@"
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
      # The orchestrator is the primary seat agent; the reviewer is a
      # read-only subagent. Markdown agents are auto-discovered, so they are
      # not duplicated in the opencodeConfig.agents attrset.
      "${configDir}/agents/orchestrator.md".source = ./agents/orchestrator.md;
      "${configDir}/agents/reviewer.md".source = ./agents/reviewer.md;
      "${configDir}/commands/review.md".source = ./commands/review.md;
      "${configDir}/commands/done.md".source = ./commands/done.md;
      # Marks an ungrouped workspace for the cleanup sweep. This is the
      # single-workspace close-out; a grouped workspace belongs to a task and
      # only the lead closes it, from its own ungrouped workspace, with
      # /task-done. The shell block runs in the session's directory, so the
      # command resolves the workspace from the cwd. The agent shell prints its
      # dev-shell load before the command's output, so the status carries a
      # ROOKERY-DONE prefix instead of being the first line.
      "${configDir}/commands/workspace-done.md".text = ''
        ---
        description: Mark the current ungrouped workspace for cleanup (not a task)
        ---
        !`rookery ls --json | jq -rs --arg dir "$PWD" 'map(. as $w | select($w.path == $dir or ($dir | startswith($w.path + "/")))) | first as $m | if $m == null then "ROOKERY-DONE unknown" elif $m.workspace == "default" then "ROOKERY-DONE primary-checkout" elif $m.task != null then "ROOKERY-DONE grouped:\($m.task)" else "ROOKERY-DONE ungrouped:\($m.workspace)" end'`

        Use this only for work that lives in one workspace with no task. To
        close a task, use `/task-done <id>` instead. Read the `ROOKERY-DONE`
        line above.

        - `ROOKERY-DONE grouped:<id>`: do not mark anything. This workspace
          belongs to task `<id>`, and a worker cannot finish its own task. Write
          your report and stop; only the lead runs `/task-done <id>`.
        - `ROOKERY-DONE ungrouped:<workspace>`: run `rookery clean --current`.
          This marks the workspace for the daily sweep. Do not force-remove
          work; if the workspace has unpushed changes, resolve them first.
        - `ROOKERY-DONE primary-checkout` or `ROOKERY-DONE unknown`: mark nothing
          and report.
      '';

      # The lead's close-out. It runs from the lead's ungrouped workspace only
      # after the person has reviewed the reports and approved closing the
      # task. It verifies that every grouped workspace is merged or empty,
      # records the outcome, and sets the task done. The lead seat stays linked
      # so a crash cannot archive the task out from under the conversation;
      # the person releases it after closing the conversation.
      "${configDir}/commands/task-done.md".text = ''
        ---
        description: Finish a reviewed task and release its workers (lead only)
        ---
        Run this only after the person has reviewed the task and approved
        closing it. Until then the lead parks its workspace and stops. A single
        workspace with no task closes with `/workspace-done`, not here.

        Finish rookery task `$ARGUMENTS` as its lead. Do not force-remove work.

        1. Read the task and its notes:
           `rookery task list --json | jq 'select(.id == "$ARGUMENTS")'`
           Every follow-up must already be a GitHub issue link or a
           `rookery wait` reason; if it is not, create the issue or add the
           wait before closing.
        2. Check every grouped workspace:
           `rookery ls --json | jq 'select(.task == "$ARGUMENTS")'`
           Stop and report if any state is not `merged` or `empty`.
        3. Record the outcome:
           `rookery task note $ARGUMENTS "closed out: <one line>"`
        4. Finish the task:
           `rookery task done $ARGUMENTS`
           `rookery clean --apply`
        5. Stop. The task keeps its lead seat, and `task archive` refuses while
           it is linked. Do not run `task release` from this live seat. The
           person closes this conversation, then from outside runs
           `rookery task release $ARGUMENTS` and
           `rookery task archive $ARGUMENTS`.
        6. Never delete the lead's own conversation. The conversation is the
           review record; only the person closes or removes it.

        Report exactly what was removed, what was kept, and why.
      '';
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
      "${configDir}/rookery-seat".source = ./rookery-seat;
      "${configDir}/osc7501".source = ./osc7501;
      "${configDir}/seat-title".source = ./seat-title;
      "${configDir}/rex-seat".source = ./rex-seat;
      "${configDir}/osc7577".source = "${osc7577Package}/share/opencode-osc7577";
    };
  };
}
