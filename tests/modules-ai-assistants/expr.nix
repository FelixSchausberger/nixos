# Test: ai-assistants module shared definitions
{flake, ...}: let
  # Get the hp-probook-wsl home config (which has ai-assistants enabled) from the flake
  homeConfig = flake.nixosConfigurations.hp-probook-wsl.config.home-manager.users.schausberger;
  lib = flake.nixosConfigurations.hp-probook-wsl.pkgs.lib;
  system = flake.nixosConfigurations.hp-probook-wsl.pkgs.stdenv.hostPlatform.system;

  # Get shared definitions
  mcpServers = homeConfig.programs.mcp.servers;
  behaviors = homeConfig.ai-assistants.behaviors.definitions;
  store = homeConfig.ai-assistants.opencode.store;
  workmuxConfig = homeConfig.xdg.configFile."workmux/config.yaml".text;
  workmuxSetupState = builtins.fromJSON (
    homeConfig.xdg.stateFile."workmux/setup.json".text or "{}"
  );
  workmuxAgents = [
    "agy"
    "claude"
    "codex"
    "copilot"
    "gemini"
    "grok"
    "opencode"
    "pi"
    "omp"
  ];
  workmuxAgentSetMatches = agents:
    builtins.sort builtins.lessThan agents
    == builtins.sort builtins.lessThan workmuxAgents;
  workmuxPackage =
    lib.findFirst (pkg: (pkg.name or "") == "workmux") null homeConfig.home.packages;
  hasWorkmux = workmuxPackage != null;
  workmuxWrapperText =
    if workmuxPackage == null
    then ""
    else workmuxPackage.text or "";
  workmuxWorkerPackage =
    lib.findFirst (pkg: (pkg.name or "") == "opencode-native-worker") null homeConfig.home.packages;
  workmuxWorkerText =
    if workmuxWorkerPackage == null
    then ""
    else workmuxWorkerPackage.text or "";
  workmuxWorkerBin =
    if workmuxWorkerPackage == null
    then ""
    else builtins.unsafeDiscardStringContext "${workmuxWorkerPackage}/bin/opencode-native-worker";
  opencodePackage = homeConfig.ai-assistants.opencode.package;
  opencodeNativeBin =
    builtins.unsafeDiscardStringContext "${opencodePackage}/bin/opencode-native";
  cliPlugins =
    (builtins.fromJSON (
      builtins.unsafeDiscardStringContext homeConfig.xdg.configFile."opencode/cli.json".text
    )).plugins
    or [
    ];
  opencodePlugins =
    (builtins.fromJSON (
      builtins.unsafeDiscardStringContext homeConfig.xdg.configFile."opencode/opencode.jsonc".text
    )).plugins
    or [
    ];
  workflowPlugin =
    lib.findFirst (
      entry:
        lib.isAttrs entry
        && lib.hasSuffix "-workflow-plugin" (entry.package or "")
    )
    null
    opencodePlugins;
in {
  # Test: MCP server definitions exist
  has_mcp_servers = builtins.length (builtins.attrNames mcpServers) > 0;
  mcp_server_count = builtins.length (builtins.attrNames mcpServers);
  mcp_server_names = builtins.attrNames mcpServers;

  # Test: nix-language-server MCP is configured correctly
  nix_lang_mcp_exists = builtins.hasAttr "nix-language-server" mcpServers;
  nix_lang_mcp_has_command = builtins.stringLength (mcpServers.nix-language-server.command or "") > 0;
  nix_lang_mcp_has_args = builtins.length (mcpServers.nix-language-server.args or []) > 0;

  # Test: NixOS MCP server is configured correctly
  nixos_mcp_exists = builtins.hasAttr "nixos" mcpServers;
  nixos_mcp_has_command = builtins.stringLength (mcpServers.nixos.command or "") > 0;

  # Test: Behavior definitions exist
  has_behaviors = builtins.length (builtins.attrNames behaviors) > 0;
  behavior_count = builtins.length (builtins.attrNames behaviors);
  behavior_names = builtins.attrNames behaviors;

  # Test: avoid-agreement behavior
  avoid_agreement_exists = builtins.hasAttr "avoid-agreement" behaviors;
  avoid_agreement_enabled = behaviors.avoid-agreement.enabled or false;
  avoid_agreement_has_content = builtins.stringLength (behaviors.avoid-agreement.content or "") > 0;

  # Test: prevent-rebuild behavior
  prevent_rebuild_exists = builtins.hasAttr "prevent-rebuild" behaviors;
  prevent_rebuild_enabled = behaviors.prevent-rebuild.enabled or false;
  prevent_rebuild_priority = behaviors.prevent-rebuild.priority or null;

  # Test: additional-context behavior
  additional_context_exists = builtins.hasAttr "additional-context" behaviors;
  additional_context_enabled = behaviors.additional-context.enabled or false;

  # Test: session store maintenance defaults. The size budget is the only
  # trigger and the destructive path ships disabled, so both are pinned here.
  store_enabled = store.enable;
  store_max_gib = store.maxStoreGib;
  store_keep_days = store.keepDays;
  store_cache_max_age_days = store.cacheMaxAgeDays;
  store_dry_run = store.dryRun;
  store_archive_dir_is_default =
    builtins.match ".*/opencode/archive/pruned" store.archiveDir != null;

  # Test: workmux module deploys the wrapper, seat config, setup state and
  # patched status plugin outside OpenCode's auto-discovered plugins directory.
  workmux_installed = hasWorkmux;
  workmux_config_present = homeConfig.xdg.configFile ? "workmux/config.yaml";
  workmux_setup_state_present = homeConfig.xdg.stateFile ? "workmux/setup.json";
  workmux_plugin_present = homeConfig.xdg.configFile ? "opencode/workmux-status";
  workmux_worktree_dir = lib.hasInfix "worktree_dir: ~/.local/share/wmseat/{project}" workmuxConfig;
  workmux_named_agent =
    workmuxWorkerBin
    != ""
    && lib.hasInfix "command: ${workmuxWorkerBin}" workmuxConfig
    && lib.hasInfix "type: opencode" workmuxConfig
    && !(lib.hasInfix "env:" workmuxConfig);
  # The wrapper bridges a missing REX_BLOCK from the live rex-seat claim for
  # the session, and defaults REX_SERVER so status tracking and seat calls use
  # one instance.
  workmux_wrapper_rex_claim =
    lib.hasInfix "OPENCODE_SESSION_ID" workmuxWrapperText
    && lib.hasInfix "/opencode/rex-seat" workmuxWrapperText
    && lib.hasInfix "block:?*" workmuxWrapperText
    && lib.hasInfix "export REX_BLOCK=\"$found\"" workmuxWrapperText;
  workmux_wrapper_rex_server =
    lib.hasInfix "export REX_SERVER=" workmuxWrapperText
    && lib.hasInfix "/rex/server.sock" workmuxWrapperText;
  workmux_wrapper_activity_helper =
    lib.hasInfix "WORKMUX_AGENT_ACTIVITY_HELPER" workmuxWrapperText
    && lib.hasInfix "workmux-active-sessions" workmuxWrapperText;
  # The wrapper passes the invoking orchestrator session id into agent panes
  # and points the patched status transition at the completion-wake helper.
  workmux_wrapper_completion_wake =
    lib.hasInfix "export WORKMUX_OWNER_SESSION_ID=\"$owner\"" workmuxWrapperText
    && lib.hasInfix "OPENCODE_SESSION_ID" workmuxWrapperText
    && lib.hasInfix "WORKMUX_COMPLETION_WAKE_HELPER" workmuxWrapperText
    && lib.hasInfix "workmux-completion-wake" workmuxWrapperText;
  # workmux injects --prompt for an opencode agent. The wrapper creates the
  # session as the worker on the shared server, queues the brief, and opens the
  # TUI at that session instead of relying on the client's startup composer.
  workmux_worker_wrapper_prompt =
    lib.hasInfix "has_prompt=1" workmuxWorkerText
    && lib.hasInfix "workmux-worker-session" workmuxWorkerText
    && lib.hasInfix "\"$session_helper\" create" workmuxWorkerText
    && lib.hasInfix "\"$session_helper\" queue" workmuxWorkerText;
  workmux_worker_wrapper_session =
    lib.hasInfix "exec \"$client\" --session \"$session\"" workmuxWorkerText
    && lib.hasInfix opencodeNativeBin workmuxWorkerText
    && !(lib.hasInfix "OPENCODE_CONFIG_CONTENT" workmuxWorkerText);
  # Without --prompt an on-demand opened background worker window looks up the
  # seat session by directory and metadata handle, attaches to it, and tells
  # the status plugin to disable its hooks for that view.
  workmux_worker_attach_lookup =
    lib.hasInfix "OPENCODE_WORKMUX_DISABLE_STATUS=1" workmuxWorkerText
    && lib.hasInfix "\"$session_helper\" find" workmuxWorkerText
    && lib.hasInfix "exec \"$client\" --session \"$session\"" workmuxWorkerText;
  # The fleet wrapper intercepts spawn (headless add receipt, worker session
  # with owner/handle metadata, queued brief) and plain send (path lookup and
  # worker-session queue; options and misses pass through to patched workmux).
  workmux_wrapper_spawn =
    lib.hasInfix "spawn" workmuxWrapperText
    && lib.hasInfix "--headless --json" workmuxWrapperText
    && lib.hasInfix "--prompt-file" workmuxWrapperText
    && lib.hasInfix "\"$session_helper\" create \"$worktree\" \"$handle\" \"$owner\" \"$handle\"" workmuxWrapperText
    && lib.hasInfix "a valid OPENCODE_SESSION_ID is required" workmuxWrapperText;
  workmux_wrapper_send =
    lib.hasInfix "path \"$handle\"" workmuxWrapperText
    && lib.hasInfix "\"$session_helper\" find" workmuxWrapperText
    && lib.hasInfix "\"$session_helper\" queue" workmuxWrapperText;
  workmux_panes_wired =
    lib.hasInfix "command: <agent>" workmuxConfig
    && lib.hasInfix "split: horizontal" workmuxConfig;
  # The sidebar orchestrator tile carries the patched `{workers}` token on the
  # first line of every layout template.
  workmux_sidebar_workers =
    lib.hasInfix "sidebar:" workmuxConfig
    && lib.hasInfix "templates:" workmuxConfig
    && lib.hasInfix "compact: \"{workers} {status_icon} {primary} {pane_suffix} {fill} {elapsed}\"" workmuxConfig
    && lib.hasInfix "- \"{workers} {primary} {pane_suffix} {fill} {elapsed}\"" workmuxConfig
    && lib.hasInfix "- \"{workers} {status_icon} {primary} {pane_suffix} {fill} {elapsed}\"" workmuxConfig;
  workmux_pre_merge_refuses = lib.hasInfix "local merge disabled: land via jjpush" workmuxConfig;
  workmux_pre_remove_policy = lib.hasInfix "/bin/wmseat-policy pre-remove" workmuxConfig;
  # The post_create hook moves the handle bookmark onto the seat working copy
  # in jj repositories only, so jjpush publishes the handle as the PR head
  # while plain Git workmux repositories keep working.
  workmux_post_create_bookmark =
    lib.hasInfix "direnv allow ." workmuxConfig
    && lib.hasInfix "if [ -d .jj ]; then jj bookmark set \"$WM_HANDLE\" -r @; fi" workmuxConfig;
  # Removal moves the quarantined worktree into the rip graveyard through the
  # post_quarantine hook instead of workmux's recursive deletion.
  workmux_post_quarantine_hook =
    lib.hasInfix "post_quarantine:" workmuxConfig
    && lib.hasInfix "/bin/wmseat-graveyard post-quarantine" workmuxConfig;
  workmux_patched_package = let
    upstreamWorkmuxBin =
      builtins.unsafeDiscardStringContext
      "${flake.inputs.workmux.packages.${system}.default}/bin/workmux";
  in
    lib.hasInfix "/bin/workmux \"$@\"" workmuxWrapperText
    && !(lib.hasInfix upstreamWorkmuxBin workmuxWrapperText);
  workmux_nerdfont = lib.hasInfix "nerdfont: true" workmuxConfig;
  workmux_auto_update_check_disabled = lib.hasInfix "auto_update_check: false" workmuxConfig;
  workmux_setup_declined_all = workmuxAgentSetMatches (workmuxSetupState.declined or []);
  workmux_setup_declined_skills_all =
    workmuxAgentSetMatches (workmuxSetupState.declined_skills or []);
  workmux_wrapper_guard = lib.hasInfix "export WORKMUX_TEST=1" workmuxWrapperText;
  workmux_wrapper_execs_upstream = lib.hasInfix "/bin/workmux \"$@\"" workmuxWrapperText;

  # Test: the server workflow plugin is configured with its jj binary, and the
  # client plugin entries in cli.json point at immutable store directories
  # instead of the ~/.config/opencode symlinks that break across activation.
  opencode_workflow_plugin =
    workflowPlugin
    != null
    && lib.hasPrefix "/nix/store/" (workflowPlugin.package or "")
    && lib.hasInfix "/bin/jj" (workflowPlugin.options.jj or "");
  cli_plugin_paths_immutable =
    builtins.length cliPlugins
    > 0
    && builtins.all (
      path:
        builtins.isString path
        && lib.hasPrefix "/nix/store/" path
        && !(lib.hasInfix "/.config/opencode/" path)
    )
    cliPlugins;
}
