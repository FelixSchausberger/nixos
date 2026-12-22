# workmux opens this command for a pane-backed seat's agent pane. With
# `--prompt`, create the worker session on the shared server, queue the brief,
# and open the TUI at that session instead of relying on the client's startup
# composer. Without `--prompt`, an on-demand opened background worker window
# looks up the seat's worker session by worktree directory and metadata handle,
# attaches to it, and sets OPENCODE_WORKMUX_DISABLE_STATUS so the status plugin
# maps workmux hooks to the disabled env and adds no agent row.
{
  writeShellScriptBin,
  coreutils,
  opencode,
  workerSession,
}:
writeShellScriptBin "opencode-native-worker" ''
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

  client="${opencode}/bin/opencode-native"
  session_helper="${workerSession}/bin/workmux-worker-session"
  dir="$(${coreutils}/bin/pwd -P)"
  title="$(${coreutils}/bin/basename "$dir")"

  if [ "$has_prompt" -eq 0 ]; then
    session="$("$session_helper" find "$dir" "$title" 2>/dev/null)" || session=""
    if [ -n "$session" ]; then
      export OPENCODE_WORKMUX_DISABLE_STATUS=1
      exec "$client" --session "$session" "''${forwarded[@]}"
    fi
    exec "$client" "''${forwarded[@]}"
  fi

  if ! session="$("$session_helper" create "$dir" "$title")"; then
    printf '%s\n' 'opencode-native-worker: cannot create the worker session; is the OpenCode server running?' >&2
    exit 1
  fi
  if ! printf '%s' "$prompt" | "$session_helper" queue "$session"; then
    printf 'opencode-native-worker: cannot queue the brief for %s\n' "$session" >&2
    exit 1
  fi

  exec "$client" --session "$session" "''${forwarded[@]}"
''
