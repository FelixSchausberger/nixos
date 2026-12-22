# Fleet workmux wrapper. It keeps the pinned workmux invocation guarded
# (WORKMUX_TEST), bridges REX_BLOCK from the rex-seat claim, defaults
# REX_SERVER, exports the activity/completion helpers, and passes the invoking
# orchestrator session id to pane-backed seats. It also intercepts two
# wrapper-level commands: `spawn` provisions a headless seat and creates/queues
# its background worker session on the shared server, and plain `send` queues
# to that worker session when one exists; every other command, including
# pane-backed send options, passes through to the patched workmux unchanged.
{
  writeShellScriptBin,
  coreutils,
  gnugrep,
  jq,
  workmux,
  workerSession,
  activeAgentSessions,
  completionWake,
}:
writeShellScriptBin "workmux" ''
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
      if ! ${coreutils}/bin/tr '\0' ' ' <"/proc/$pid/cmdline" |
        ${gnugrep}/bin/grep -q 'opencode'; then
        continue
      fi
      block="$(${coreutils}/bin/cat "$claim")"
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
    export REX_SERVER="''${XDG_RUNTIME_DIR:-/run/user/$(${coreutils}/bin/id -u)}/rex/server.sock"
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

  session_helper="${workerSession}/bin/workmux-worker-session"
  jq="${jq}/bin/jq"

  if [ "''${1-}" = "spawn" ]; then
    shift
    task=""
    base=""
    brief=""
    while [ "$#" -gt 0 ]; do
      case "$1" in
        --base)
          if [ "$#" -lt 2 ] || [ -z "''${2:-}" ]; then
            printf '%s\n' 'workmux spawn: --base requires a value' >&2
            exit 2
          fi
          base="$2"
          shift 2
          ;;
        --base=*)
          base="''${1#--base=}"
          if [ -z "$base" ]; then
            printf '%s\n' 'workmux spawn: --base requires a value' >&2
            exit 2
          fi
          shift
          ;;
        --prompt-file)
          if [ "$#" -lt 2 ] || [ -z "''${2:-}" ]; then
            printf '%s\n' 'workmux spawn: --prompt-file requires a path' >&2
            exit 2
          fi
          brief="$2"
          shift 2
          ;;
        --prompt-file=*)
          brief="''${1#--prompt-file=}"
          if [ -z "$brief" ]; then
            printf '%s\n' 'workmux spawn: --prompt-file requires a path' >&2
            exit 2
          fi
          shift
          ;;
        -*)
          printf 'workmux spawn: unknown option %s\n' "$1" >&2
          exit 2
          ;;
        *)
          if [ -n "$task" ]; then
            printf 'workmux spawn: unexpected argument %s\n' "$1" >&2
            exit 2
          fi
          task="$1"
          shift
          ;;
      esac
    done

    if [ -z "$task" ]; then
      printf '%s\n' 'usage: workmux spawn <task> --base <ref> --prompt-file <brief>' >&2
      exit 2
    fi
    if [ -z "$brief" ]; then
      printf '%s\n' 'workmux spawn: --prompt-file <brief> is required' >&2
      exit 2
    fi
    if [ ! -f "$brief" ] || [ ! -r "$brief" ]; then
      printf 'workmux spawn: brief %s is not a readable file for %s\n' "$brief" "$task" >&2
      exit 1
    fi
    if [ -z "$owner" ]; then
      printf '%s\n' 'workmux spawn: a valid OPENCODE_SESSION_ID is required to own the worker session' >&2
      exit 1
    fi

    add_args=(add "$task" --headless --json)
    if [ -n "$base" ]; then
      add_args+=(--base "$base")
    fi
    if ! receipt="$(${workmux}/bin/workmux "''${add_args[@]}")"; then
      printf 'workmux spawn: cannot provision seat %s\n' "$task" >&2
      exit 1
    fi

    handle="$(printf '%s' "$receipt" | "$jq" -r '.handle // empty')" || handle=""
    worktree="$(printf '%s' "$receipt" | "$jq" -r 'if (.working_directory // "") != "" then .working_directory else (.worktree_path // "") end')" || worktree=""
    if [ -z "$handle" ] || [ -z "$worktree" ]; then
      printf '%s\n' 'workmux spawn: the workmux receipt has no handle or worktree path' >&2
      exit 1
    fi

    if ! session="$("$session_helper" create "$worktree" "$handle" "$owner" "$handle")"; then
      printf 'workmux spawn: cannot create the worker session for %s (%s)\n' "$handle" "$worktree" >&2
      exit 1
    fi
    if ! "$session_helper" queue "$session" <"$brief"; then
      printf 'workmux spawn: cannot queue the brief for %s (%s)\n' "$handle" "$worktree" >&2
      exit 1
    fi
    printf 'workmux spawn: %s ready at %s (session %s)\n' "$handle" "$worktree" "$session"
    exit 0
  fi

  if [ "''${1-}" = "send" ] && [ "$#" -eq 3 ]; then
    handle="$2"
    message="$3"
    plain=1
    case "$handle" in
      "" | -*) plain=0 ;;
    esac
    case "$message" in
      -*) plain=0 ;;
    esac
    if [ "$plain" -eq 1 ]; then
      worktree="$(${workmux}/bin/workmux path "$handle" 2>/dev/null)" || worktree=""
      if [ -n "$worktree" ]; then
        session="$("$session_helper" find "$worktree" "$handle" 2>/dev/null)" || session=""
        if [ -n "$session" ]; then
          if ! printf '%s' "$message" | "$session_helper" queue "$session"; then
            printf 'workmux send: cannot queue the message for %s (%s)\n' "$handle" "$worktree" >&2
            exit 1
          fi
          exit 0
        fi
      fi
    fi
  fi

  exec ${workmux}/bin/workmux "$@"
''
