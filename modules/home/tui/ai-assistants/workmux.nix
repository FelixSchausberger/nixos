{
  config,
  inputs,
  lib,
  pkgs,
  ...
}: let
  system = pkgs.stdenv.hostPlatform.system;

  upstreamWorkmux = inputs.workmux.packages.${system}.default;

  # Pinned workmux renames a removed worktree to a quarantine path and then
  # recursively deletes it, silently dropping ignored and untracked files
  # instead of moving them to the rip graveyard. The patch adds a
  # post_quarantine hook that runs after quarantine and Git/jj cleanup instead
  # of that delete; when configured, a hook failure or a leftover quarantine
  # directory fails closed without deleting it.
  #
  # Pinned workmux also prunes agent state as soon as a pane leaves the
  # multiplexer snapshot, even while the agent's shared OpenCode server session
  # keeps working. The second patch retains the last known state only while
  # that server session is active (and no live pane has replaced it), then
  # prunes it when the session stops; a failed or absent query falls back to
  # the pane-only reconcile.
  #
  # The third patch carries the owning orchestrator session id captured at
  # `workmux add` into the worker agent pane and its status state, and invokes
  # the completion-wake helper only on a working/waiting -> done transition.
  patchedWorkmux = upstreamWorkmux.overrideAttrs (old: {
    patches =
      (old.patches or [])
      ++ [
        ./workmux-post-quarantine.patch
        ./workmux-active-session-retention.patch
        ./workmux-completion-wake.patch
      ];
    # Upstream state::store test writes a replacement within the same
    # filesystem timestamp tick in the build sandbox, so conditional
    # consumption mistakes it for the consumed file and unwraps None. It is
    # unrelated to the removal hook; skip only that test and keep the suite.
    checkFlags =
      (old.checkFlags or [])
      ++ [
        "--skip"
        "state::store::tests::conditional_consumption_preserves_atomic_replacement"
      ];
  });

  # Read-only query of the shared OpenCode server's active session ids for the
  # patched reconcile. The service registration supplies the loopback URL and
  # basic-auth password; the header is passed to curl on stdin so the password
  # never appears in argv. A missing, stale or unreachable registration exits
  # nonzero and leaves reconciliation pane-only.
  activeAgentSessions = pkgs.writeShellApplication {
    name = "workmux-active-sessions";
    runtimeInputs = [pkgs.coreutils pkgs.curl pkgs.jq];
    text = ''
      set -euo pipefail

      state="''${XDG_STATE_HOME:-$HOME/.local/state}/opencode"
      url=""
      password=""
      for name in service-prod.json service.json; do
        file="$state/$name"
        [ -f "$file" ] || continue
        candidate_pid="$(jq -r '.pid // empty' "$file" 2>/dev/null || true)"
        candidate_url="$(jq -r '.url // empty' "$file" 2>/dev/null || true)"
        candidate_password="$(jq -r '.password // empty' "$file" 2>/dev/null || true)"
        if [ -n "$candidate_pid" ] && [ -d "/proc/$candidate_pid" ] && [ -n "$candidate_url" ] && [ -n "$candidate_password" ]; then
          url="''${candidate_url%/}"
          password="$candidate_password"
          break
        fi
      done
      if [ -z "$url" ]; then
        exit 1
      fi

      token="$(printf 'opencode:%s' "$password" | base64 -w0)"
      printf 'header = "Authorization: Basic %s"\n' "$token" |
        curl --config - --fail --silent --show-error --noproxy '*' --connect-timeout 1 --max-time 2 "$url/api/session/active"
    '';
  };

  # Queue a completion prompt to the owning orchestrator session on a worker
  # done transition. The patched workmux invokes it from the status transition
  # path with the owner id stored in agent state; it reuses the shared server
  # prompt API through the fleet client and fails quietly when no owner exists.
  completionWake = pkgs.callPackage ../../../../pkgs/workmux-completion-wake {
    opencode = config.ai-assistants.opencode.package;
  };

  # v0.1.287's first-run wizard filters status-tracking hooks by `declined`
  # but ignores `declined_skills` for bundled skills, so a first TTY
  # `workmux add` would prompt and write unmanaged files. WORKMUX_TEST=1 is
  # checked only by prompt_wizard, nerdfont::prompt_setup and antigravity
  # detection; nerdfont: true in config.yaml covers the icon prompt, and
  # setup.json declines every agent for the hooks prompt. Wrapping avoids
  # patching the Rust package and its rebuild cost.
  #
  # The Rex backend needs REX_BLOCK, and the state inventory behind
  # `status --json` treats REX_SERVER as the instance id. Agent shell commands
  # run on the shared OpenCode server, which carries OPENCODE_SESSION_ID but no
  # REX_BLOCK, so bridge the block from the rex-seat claim for that session.
  # Without exactly one live claim, refuse instead of letting workmux fall back
  # to tmux, which is not installed. The client-side status plugin's child
  # `workmux` calls receive REX_BLOCK from the patched tui.ts but not
  # REX_SERVER, so they need the same default endpoint to record under the
  # instance the seat calls use. WORKMUX_AGENT_ACTIVITY_HELPER lets the patched
  # reconcile check whether a pane-less agent's shared server session is still
  # active before keeping its last known state. WORKMUX_OWNER_SESSION_ID passes
  # the invoking OpenCode session id into agent panes created by `add`, and
  # WORKMUX_COMPLETION_WAKE_HELPER queues the completion prompt on worker done.
  workmux = pkgs.writeShellScriptBin "workmux" ''
    set -euo pipefail
    export WORKMUX_TEST=1

    if [ -z "''${REX_BLOCK:-}" ]; then
      id="''${OPENCODE_SESSION_ID:-}"
      case "$id" in
        ses_*) ;;
        *)
          printf '%s\n' 'workmux: OPENCODE_SESSION_ID is not set or invalid; refusing to run without a Rex pane' >&2
          exit 1
          ;;
      esac
      case "$id" in
        *[!A-Za-z0-9_]*)
          printf 'workmux: invalid OPENCODE_SESSION_ID %s\n' "$id" >&2
          exit 1
          ;;
      esac

      state="''${XDG_STATE_HOME:-$HOME/.local/state}/opencode/rex-seat"
      found=""
      for claim in "$state/$id".*; do
        [ -f "$claim" ] || continue
        pid="''${claim##*.}"
        case "$pid" in
          "" | *[!0-9]*) continue ;;
        esac
        [ -d "/proc/$pid" ] || continue
        if ! ${pkgs.coreutils}/bin/tr '\0' ' ' <"/proc/$pid/cmdline" |
          ${pkgs.gnugrep}/bin/grep -q 'opencode'; then
          continue
        fi
        block="$(${pkgs.coreutils}/bin/cat "$claim")"
        case "$block" in
          block:?*) ;;
          *)
            printf 'workmux: Rex claim %s has no block; refusing to guess the pane\n' "$claim" >&2
            exit 1
            ;;
        esac
        if [ -n "$found" ]; then
          printf 'workmux: more than one live Rex claim for %s; refusing to guess the pane\n' "$id" >&2
          exit 1
        fi
        found="$block"
      done
      if [ -z "$found" ]; then
        printf 'workmux: no live Rex claim for %s; open the conversation in the TUI first\n' "$id" >&2
        exit 1
      fi
      export REX_BLOCK="$found"
    fi

    if [ -z "''${REX_SERVER:-}" ]; then
      export REX_SERVER="''${XDG_RUNTIME_DIR:-/run/user/$(${pkgs.coreutils}/bin/id -u)}/rex/server.sock"
    fi

    export WORKMUX_AGENT_ACTIVITY_HELPER="${activeAgentSessions}/bin/workmux-active-sessions"
    export WORKMUX_COMPLETION_WAKE_HELPER="${completionWake}/bin/workmux-completion-wake"

    owner="''${OPENCODE_SESSION_ID:-}"
    case "$owner" in
      ses_*) ;;
      *) owner="" ;;
    esac
    case "$owner" in
      *[!A-Za-z0-9_]*) owner="" ;;
    esac
    if [ -n "$owner" ]; then
      export WORKMUX_OWNER_SESSION_ID="$owner"
    else
      unset WORKMUX_OWNER_SESSION_ID
    fi

    exec ${patchedWorkmux}/bin/workmux "$@"
  '';

  # workmux appends the brief as `--prompt "$(cat .workmux/PROMPT-*.md)"` for
  # an `opencode` agent. The native TUI only submits its own `--prompt` after
  # the composer and model catalog are ready, and a cold start can drop it; its
  # Home agent selection also ignores default_agent at the client. Create the
  # session on the shared server with the durable worker agent, queue the brief
  # there, and open the TUI at that session instead. Without `--prompt` (a
  # manual client) pass the arguments through unchanged.
  nativeWorker = pkgs.writeShellScriptBin "opencode-native-worker" ''
    set -euo pipefail

    prompt=""
    has_prompt=0
    forwarded=()
    while [ "$#" -gt 0 ]; do
      case "$1" in
        --prompt)
          if [ "$#" -lt 2 ]; then
            printf '%s\n' 'opencode-native-worker: --prompt requires a value' >&2
            exit 1
          fi
          prompt="$2"
          has_prompt=1
          shift 2
          ;;
        --prompt=*)
          prompt="''${1#--prompt=}"
          has_prompt=1
          shift
          ;;
        *)
          forwarded+=("$1")
          shift
          ;;
      esac
    done

    client=${config.ai-assistants.opencode.package}/bin/opencode-native
    if [ "$has_prompt" -eq 0 ]; then
      exec "$client" "''${forwarded[@]}"
    fi

    api=${config.ai-assistants.opencode.package}/bin/opencode
    jq=${pkgs.jq}/bin/jq
    dir="$(${pkgs.coreutils}/bin/pwd -P)"
    title="$(${pkgs.coreutils}/bin/basename "$dir")"

    payload="$("$jq" -n --arg dir "$dir" --arg title "$title" \
      '{location: {directory: $dir}, agent: "worker", title: $title}')" ||
      { printf '%s\n' 'opencode-native-worker: cannot build the session request' >&2; exit 1; }
    response="$("$api" api post /api/session -d "$payload")" ||
      { printf '%s\n' 'opencode-native-worker: cannot create the worker session; is the OpenCode server running?' >&2; exit 1; }
    session="$(printf '%s' "$response" | "$jq" -r '.data.id // empty')" ||
      { printf '%s\n' 'opencode-native-worker: cannot read the session response' >&2; exit 1; }
    case "$session" in
      ses_*) ;;
      *)
        printf '%s\n' 'opencode-native-worker: the server did not return a session id' >&2
        exit 1
        ;;
    esac
    case "$session" in
      *[!A-Za-z0-9_]*)
        printf 'opencode-native-worker: invalid session id %s\n' "$session" >&2
        exit 1
        ;;
    esac

    queue="$("$jq" -n --arg text "$prompt" '{text: $text, delivery: "queue"}')" ||
      { printf '%s\n' 'opencode-native-worker: cannot build the prompt request' >&2; exit 1; }
    "$api" api post "/api/session/$session/prompt" -d "$queue" >/dev/null ||
      { printf 'opencode-native-worker: cannot queue the brief for %s\n' "$session" >&2; exit 1; }

    exec "$client" --session "$session" "''${forwarded[@]}"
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

  # Removal gate in front of workmux's worktree delete. workmux creates the
  # handle bookmark on the base commit; the post_create hook moves it onto the
  # seat working copy so jjpush publishes the handle as the PR head. pre_remove
  # queries the handle plus local bookmarks on the worktree's @ so seats created
  # before that hook still resolve their description-bookmark PR. Every PR found
  # must be MERGED, and an unreadable, unknown or gh-failed result fails closed.
  # A scratch seat has no PR at all, so WMSEAT_ALLOW_REMOVE=1 unlocks only the
  # empty union, never an OPEN or CLOSED PR. workmux seats have no owner or wait
  # markers.
  wmseatPolicy = pkgs.writeShellApplication {
    name = "wmseat-policy";
    runtimeInputs = with pkgs; [
      coreutils
      gh
      jq
      jujutsu
    ];
    text = ''
      set -euo pipefail

      squash_merge_path() {
        printf 'wmseat-policy: %s\n' "$1"
        printf '%s\n' 'wmseat-policy: squash-merge path: workmux remove --keep-branch, then jj-tidy'
      }

      pre_remove() {
        local handle="''${WM_HANDLE:-}"
        local worktree="''${WM_WORKTREE_PATH:-}"
        local candidate
        local bookmarks
        local output
        local count
        local total=0
        local bad_states=""
        local state
        local -a candidates=()

        if [ -z "$handle" ]; then
          printf '%s\n' 'wmseat-policy: WM_HANDLE is not set; refusing removal' >&2
          exit 1
        fi
        if [ -z "$worktree" ] || [ ! -d "$worktree" ]; then
          printf 'wmseat-policy: WM_WORKTREE_PATH for %s is missing; refusing removal\n' "$handle" >&2
          exit 1
        fi

        add_candidate() {
          local name="$1"
          local existing
          [ -n "$name" ] || return 0
          for existing in "''${candidates[@]}"; do
            if [ "$existing" = "$name" ]; then
              return 0
            fi
          done
          candidates+=("$name")
        }

        add_candidate "$handle"

        # Seats created before the post_create bookmark hook keep the handle on
        # the base commit and publish a bookmark on @ instead; query both.
        if [ -d "$worktree/.jj" ]; then
          if ! bookmarks="$(
            cd "$worktree" &&
              jj --ignore-working-copy --no-pager --color=never log --no-graph -r '@' -T 'local_bookmarks.map(|b| b.name() ++ "\n").join("")'
          )"; then
            printf 'wmseat-policy: cannot read jj bookmarks in %s for %s; refusing removal\n' "$worktree" "$handle" >&2
            exit 1
          fi
          while IFS= read -r candidate; do
            [ -n "$candidate" ] || continue
            case "$candidate" in
              main | testing-* | done/*) continue ;;
            esac
            add_candidate "$candidate"
          done <<<"$bookmarks"
        fi

        for candidate in "''${candidates[@]}"; do
          if ! output="$(gh pr list --state all --head="$candidate" --json state)"; then
            printf 'wmseat-policy: gh pr list failed for %s; refusing removal\n' "$candidate" >&2
            exit 1
          fi
          if ! jq -e 'type == "array" and all(.[]; type == "object")' <<<"$output" >/dev/null 2>&1; then
            printf 'wmseat-policy: invalid gh output for %s; refusing removal\n' "$candidate" >&2
            exit 1
          fi
          count="$(jq 'length' <<<"$output")"
          total=$((total + count))
          if [ "$count" -gt 0 ] && ! jq -e 'all(.[]; .state == "MERGED")' <<<"$output" >/dev/null 2>&1; then
            state="$(jq -r '[.[] | if (.state | type) == "string" then .state else "UNKNOWN" end] | unique | join(",")' <<<"$output" 2>/dev/null || printf 'UNKNOWN')"
            bad_states="''${bad_states:+$bad_states,}$state"
          fi
        done

        if [ "$total" -eq 0 ]; then
          if [ "''${WMSEAT_ALLOW_REMOVE:-}" = 1 ]; then
            squash_merge_path "no PR for scratch seat $handle; WMSEAT_ALLOW_REMOVE=1 allows removal"
            return 0
          fi
          printf 'wmseat-policy: no PR found for %s; refusing removal (set WMSEAT_ALLOW_REMOVE=1 only for a scratch seat)\n' "$handle" >&2
          squash_merge_path "land via jjpush before removing a seat" >&2
          exit 1
        fi

        if [ -n "$bad_states" ]; then
          printf 'wmseat-policy: PR state for %s is %s, not MERGED; refusing removal\n' "$handle" "$bad_states" >&2
          squash_merge_path "land via jjpush and wait for the merge before removing" >&2
          exit 1
        fi

        squash_merge_path "PR for $handle is MERGED; removal allowed"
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

  # Post-quarantine hook for workmux removal. The worktree has already been
  # renamed to WM_QUARANTINE_PATH and its Git/jj metadata cleaned; moving that
  # directory into the shared rip graveyard keeps ignored/untracked files
  # restorable with `rip -s`/`rip -u` instead of deleting them. workmux treats
  # any non-zero exit as failure and retains the quarantine directory, so bad
  # arguments or a failed rip never fall back to recursive deletion.
  wmseatGraveyard = pkgs.writeShellApplication {
    name = "wmseat-graveyard";
    text = ''
      set -euo pipefail

      post_quarantine() {
        local handle="''${WM_HANDLE:-}"
        local quarantine="''${WM_QUARANTINE_PATH:-}"

        if [ -z "$handle" ]; then
          printf '%s\n' 'wmseat-graveyard: WM_HANDLE is not set; refusing to remove the quarantine directory' >&2
          exit 1
        fi
        if [ -z "$quarantine" ]; then
          printf 'wmseat-graveyard: WM_QUARANTINE_PATH is not set for %s; refusing to remove the quarantine directory\n' "$handle" >&2
          exit 1
        fi
        if [ ! -d "$quarantine" ]; then
          printf 'wmseat-graveyard: quarantine path %s for %s is not an existing directory; refusing to remove it\n' "$quarantine" "$handle" >&2
          exit 1
        fi

        export RIP_GRAVEYARD="${config.ai-assistants.safeRm.graveyard.path}"
        if ! ${pkgs.rip2}/bin/rip -f -- "$quarantine"; then
          printf 'wmseat-graveyard: rip failed to move quarantine %s for %s into %s; refusing to delete it\n' "$quarantine" "$handle" "$RIP_GRAVEYARD" >&2
          exit 1
        fi
      }

      case "''${1-}" in
        post-quarantine) post_quarantine ;;
        *)
          printf '%s\n' 'usage: wmseat-graveyard post-quarantine' >&2
          exit 2
          ;;
      esac
    '';
  };

  # Patch the pinned workmux status plugin in place. Its TUI half reads the
  # pane block from OPENCODE_REX_BLOCK (the native wrapper's bridge) or the
  # REX_BLOCK it falls back to, must pass REX_BLOCK to the workmux child
  # because the JS host strips it from the plugin environment, and reports the
  # OpenCode session id with every hook so a closed pane's state can be
  # checked against the shared server's active sessions. It also reports the
  # owning orchestrator session id carried in the worker pane environment so
  # the status transition can wake that session on completion.
  workmuxStatusPlugin = pkgs.runCommand "opencode-workmux-status" {} ''
    cp -r ${inputs.workmux}/resources/opencode/v2/workmux-status $out
    chmod -R u+w $out

    ${pkgs.patch}/bin/patch -d $out -p1 < ${./workmux-status-active-session.patch}
    ${pkgs.patch}/bin/patch -d $out -p1 < ${./workmux-status-owner-session.patch}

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
        ${lib.escapeShellArg "    const child = spawn('workmux', args, { stdio: [input ? 'pipe' : 'ignore', 'ignore', 'ignore'], timeout: 3000 });"} \
        ${lib.escapeShellArg (
      "    const child = spawn('workmux', args, {\n"
      + "      stdio: [input ? 'pipe' : 'ignore', 'ignore', 'ignore'],\n"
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
        # Shared native client.
        native-worker:
          command: ${nativeWorker}/bin/opencode-native-worker
          type: opencode
      agent: native-worker
      panes:
        - command: <agent>
          focus: true
        - split: horizontal
      hook_shell: ["bash", "-lc"]
      # workmux creates the handle bookmark on the base commit; move it onto the
      # workspace working copy so jjpush publishes the handle as the PR head.
      post_create:
        - 'if [ -f .envrc ]; then direnv allow .; fi'
        - 'if [ -d .jj ]; then jj bookmark set "$WM_HANDLE" -r @; fi'
      pre_merge:
        - "printf '%s\\n' 'local merge disabled: land via jjpush' >&2; exit 1"
      pre_remove:
        - "${wmseatPolicy}/bin/wmseat-policy pre-remove"
      post_quarantine:
        - "${wmseatGraveyard}/bin/wmseat-graveyard post-quarantine"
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
