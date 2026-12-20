# Queue a completion prompt to the owning orchestrator session when a worker
# status transitions to done. The patched workmux status path invokes this
# helper with the owner session id, worker session id, workdir and window name.
# It uses the shared OpenCode server prompt API through the fleet `opencode`
# CLI, the same queue path the native worker wrapper uses. Missing or invalid
# ids are a quiet no-op; server failures and timeouts fail non-zero so workmux
# logs them without failing the status update.
{
  writeShellApplication,
  coreutils,
  jq,
  opencode,
}:
writeShellApplication {
  name = "workmux-completion-wake";
  runtimeInputs = [coreutils jq];
  text = ''
    set -euo pipefail

    owner="''${1-}"
    worker="''${2-}"
    workdir="''${3-}"
    window="''${4-}"

    # The owner session id becomes a prompt path segment, so accept only the
    # OpenCode session id shape and drop anything else quietly.
    case "$owner" in
      ses_*) ;;
      *) exit 0 ;;
    esac
    case "$owner" in
      *[!A-Za-z0-9_]*) exit 0 ;;
    esac
    if [ -n "$worker" ] && [ "$worker" = "$owner" ]; then
      exit 0
    fi

    handle=""
    if [ -n "$workdir" ]; then
      handle="$(basename -- "$workdir")"
    fi
    if [ -z "$handle" ] && [ -n "$window" ]; then
      handle="''${window#wm-}"
    fi
    [ -n "$handle" ] || handle="worker"

    text="Worker seat ''${handle} reached done."
    if [ -n "$workdir" ]; then
      text="''${text} Read its report and REVIEW.md in ''${workdir} and continue the workflow."
    else
      text="''${text} Read its report and REVIEW.md and continue the workflow."
    fi

    payload="$(jq -n --arg text "$text" '{text: $text, delivery: "queue"}')" || exit 1
    timeout 2 "${opencode}/bin/opencode" api post "/api/session/$owner/prompt" -d "$payload" >/dev/null || {
      printf 'workmux-completion-wake: could not queue the completion prompt for %s\n' "$owner" >&2
      exit 1
    }
  '';
}
