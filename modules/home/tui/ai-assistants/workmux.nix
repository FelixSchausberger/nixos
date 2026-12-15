{
  inputs,
  lib,
  pkgs,
  ...
}: let
  system = pkgs.stdenv.hostPlatform.system;

  upstreamWorkmux = inputs.workmux.packages.${system}.default;

  # v0.1.287's first-run wizard filters status-tracking hooks by `declined`
  # but ignores `declined_skills` for bundled skills, so a first TTY
  # `workmux add` would prompt and write unmanaged files. WORKMUX_TEST=1 is
  # checked only by prompt_wizard, nerdfont::prompt_setup and antigravity
  # detection; nerdfont: true in config.yaml covers the icon prompt, and
  # setup.json declines every agent for the hooks prompt. Wrapping avoids
  # patching the Rust package and its rebuild cost.
  workmux = pkgs.writeShellScriptBin "workmux" ''
    export WORKMUX_TEST=1
    exec ${upstreamWorkmux}/bin/workmux "$@"
  '';

  # workmux renders a named agent's env map as `env K=V opencode-native ...`.
  # In fish, env is a grc wrapper function (grc.wrap env in grc.fish), and
  # running opencode-native through it fails with ENOTTY ("terminal I/O
  # failed: Inappropriate ioctl for device"). This bash wrapper sets the same
  # variable without invoking env or a fish function.
  nativeWorker = pkgs.writeShellScriptBin "opencode-native-worker" ''
    export OPENCODE_CONFIG_CONTENT='{"default_agent":"worker"}'
    exec opencode-native "$@"
  '';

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

  # Removal gate in front of workmux's worktree delete. jjpush remains the
  # only landing path: a PR-backed seat may only be removed after its PR is
  # MERGED, and an unreadable or unknown result fails closed. A scratch seat
  # has no PR at all, so WMSEAT_ALLOW_REMOVE=1 unlocks only the empty result,
  # never an OPEN or CLOSED PR. workmux seats have no owner or wait markers.
  wmseatPolicy = pkgs.writeShellApplication {
    name = "wmseat-policy";
    runtimeInputs = with pkgs; [
      coreutils
      gh
      jq
    ];
    text = ''
      set -euo pipefail

      squash_merge_path() {
        printf 'wmseat-policy: %s\n' "$1"
        printf '%s\n' 'wmseat-policy: squash-merge path: workmux remove --keep-branch, then jj-tidy'
      }

      pre_remove() {
        local handle="''${WM_HANDLE:-}"
        local output
        local state

        if [ -z "$handle" ]; then
          printf '%s\n' 'wmseat-policy: WM_HANDLE is not set; refusing removal' >&2
          exit 1
        fi

        if ! output="$(gh pr list --state all --head "$handle" --json state)"; then
          printf 'wmseat-policy: gh pr list failed for %s; refusing removal\n' "$handle" >&2
          exit 1
        fi
        if ! jq -e 'type == "array"' <<<"$output" >/dev/null 2>&1; then
          printf 'wmseat-policy: invalid gh output for %s; refusing removal\n' "$handle" >&2
          exit 1
        fi

        if [ "$(jq 'length' <<<"$output")" -eq 0 ]; then
          if [ "''${WMSEAT_ALLOW_REMOVE:-}" = 1 ]; then
            squash_merge_path "no PR for scratch seat $handle; WMSEAT_ALLOW_REMOVE=1 allows removal"
            return 0
          fi
          printf 'wmseat-policy: no PR found for %s; refusing removal (set WMSEAT_ALLOW_REMOVE=1 only for a scratch seat)\n' "$handle" >&2
          squash_merge_path "land via jjpush before removing a seat" >&2
          exit 1
        fi

        if jq -e 'all(.[]; .state == "MERGED")' <<<"$output" >/dev/null 2>&1; then
          state="MERGED"
        else
          state="$(jq -r '[.[] | (.state // "UNKNOWN")] | join(",")' <<<"$output" 2>/dev/null || printf 'UNKNOWN')"
          printf 'wmseat-policy: PR state for %s is %s, not MERGED; refusing removal\n' "$handle" "$state" >&2
          squash_merge_path "land via jjpush and wait for the merge before removing" >&2
          exit 1
        fi

        squash_merge_path "PR for $handle is $state; removal allowed"
      }

      case "''${1-}" in
        pre-remove) pre_remove ;;
        *)
          printf '%s\n' 'usage: wmseat-policy pre-remove' >&2
          exit 2
          ;;
      esac
    '';
  };

  # Patch the pinned workmux status plugin in place. Its TUI half reads the
  # pane block from OPENCODE_REX_BLOCK (the native wrapper's bridge) or the
  # REX_BLOCK it falls back to, and must pass REX_BLOCK to the workmux child
  # because the JS host strips it from the plugin environment.
  workmuxStatusPlugin = pkgs.runCommand "opencode-workmux-status" {} ''
    cp -r ${inputs.workmux}/resources/opencode/v2/workmux-status $out
    chmod -R u+w $out

    substituteInPlace $out/tui.ts \
      --replace-fail \
        ${lib.escapeShellArg "    kitty: !!process.env.KITTY_WINDOW_ID,"} \
        ${lib.escapeShellArg (
      "    kitty: !!process.env.KITTY_WINDOW_ID,\n"
      + "    rex: !!(process.env.OPENCODE_REX_BLOCK ?? process.env.REX_BLOCK),"
    )} \
      --replace-fail \
        ${lib.escapeShellArg "  return panes.kitty;"} \
        ${lib.escapeShellArg (
      "  if (process.env.KITTY_WINDOW_ID) return panes.kitty;\n"
      + "  if (process.env.OPENCODE_REX_BLOCK ?? process.env.REX_BLOCK) return panes.rex;\n"
      + "  return false;"
    )} \
      --replace-fail \
        ${lib.escapeShellArg "    const child = spawn('workmux', args, { stdio: [prompt === undefined ? 'ignore' : 'pipe', 'ignore', 'ignore'], timeout: 3000 });"} \
        ${lib.escapeShellArg (
      "    const child = spawn('workmux', args, {\n"
      + "      stdio: [prompt === undefined ? 'ignore' : 'pipe', 'ignore', 'ignore'],\n"
      + "      timeout: 3000,\n"
      + "      env: {\n"
      + "        ...process.env,\n"
      + "        REX_BLOCK: process.env.OPENCODE_REX_BLOCK ?? process.env.REX_BLOCK,\n"
      + "      },\n"
      + "    });"
    )}
  '';
in {
  home.packages = [workmux nativeWorker];

  xdg.configFile = {
    "workmux/config.yaml".text = ''
      worktree_dir: ~/.local/share/wmseat/{project}
      window_prefix: "wm-"
      mode: window
      nerdfont: true
      auto_update_check: false
      agents:
        # Shared native client. opencode-native-trial is the fallback if the
        # runtime gate shows the shared server cannot apply the inline config.
        native-worker:
          command: ${nativeWorker}/bin/opencode-native-worker
          type: opencode
      agent: native-worker
      panes:
        - command: <agent>
          focus: true
        - split: horizontal
      hook_shell: ["bash", "-lc"]
      post_create:
        - 'if [ -f .envrc ]; then direnv allow .; fi'
      pre_merge:
        - "printf '%s\\n' 'local merge disabled: land via jjpush' >&2; exit 1"
      pre_remove:
        - "${wmseatPolicy}/bin/wmseat-policy pre-remove"
    '';

    # Client-side plugin kept outside the auto-discovered plugins/ directory so
    # the shared server role never loads it.
    "opencode/workmux-status".source = workmuxStatusPlugin;
  };

  xdg.stateFile."workmux/setup.json".text =
    builtins.toJSON {
      declined = workmuxAgents;
      declined_skills = workmuxAgents;
    }
    + "\n";
}
