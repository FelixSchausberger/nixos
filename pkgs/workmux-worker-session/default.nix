# Shared OpenCode worker session operations for the workmux seat lifecycle.
# `create` posts a worker session at a worktree (optionally carrying the
# workmux owner/handle metadata), `queue` reads a prompt from stdin and queues
# it with delivery queue, and `find` looks up the root worker session for a
# worktree by metadata handle. Both the workmux wrapper (spawn/send) and the
# native worker wrapper use this so the server API payloads have one source.
{
  writeShellApplication,
  coreutils,
  jq,
  opencode,
}:
writeShellApplication {
  name = "workmux-worker-session";
  runtimeInputs = [coreutils jq];
  text = ''
    set -euo pipefail

    api="${opencode}/bin/opencode"

    usage() {
      printf '%s\n' 'usage: workmux-worker-session create <directory> <title> [owner handle] | queue <session> | find <directory> <handle>' >&2
      exit 2
    }

    valid_session_id() {
      case "$1" in
        ses_*) ;;
        *) return 1 ;;
      esac
      case "$1" in
        *[!A-Za-z0-9_]*) return 1 ;;
      esac
      return 0
    }

    case "''${1-}" in
      create)
        shift
        if [ "$#" -ne 2 ] && [ "$#" -ne 4 ]; then usage; fi
        dir="$1"
        title="$2"
        if [ -z "$dir" ] || [ -z "$title" ]; then
          printf '%s\n' 'workmux-worker-session: directory and title are required' >&2
          exit 1
        fi
        if [ "$#" -eq 4 ]; then
          owner="$3"
          handle="$4"
          if ! valid_session_id "$owner" || [ -z "$handle" ]; then
            printf 'workmux-worker-session: invalid owner %s or handle %s\n' "$owner" "$handle" >&2
            exit 1
          fi
          payload="$(jq -n --arg dir "$dir" --arg title "$title" --arg owner "$owner" --arg handle "$handle" \
            '{location: {directory: $dir}, agent: "worker", title: $title, metadata: {workmux: {owner: $owner, handle: $handle}}}')" ||
            { printf '%s\n' 'workmux-worker-session: cannot build the session request' >&2; exit 1; }
        else
          payload="$(jq -n --arg dir "$dir" --arg title "$title" \
            '{location: {directory: $dir}, agent: "worker", title: $title}')" ||
            { printf '%s\n' 'workmux-worker-session: cannot build the session request' >&2; exit 1; }
        fi
        response="$("$api" api post /api/session -d "$payload")" ||
          { printf '%s\n' 'workmux-worker-session: cannot create the worker session; is the OpenCode server running?' >&2; exit 1; }
        session="$(printf '%s' "$response" | jq -r '.data.id // empty')" ||
          { printf '%s\n' 'workmux-worker-session: cannot read the session response' >&2; exit 1; }
        if ! valid_session_id "$session"; then
          printf 'workmux-worker-session: the server did not return a valid session id (%s)\n' "$session" >&2
          exit 1
        fi
        printf '%s\n' "$session"
        ;;
      queue)
        shift
        if [ "$#" -ne 1 ]; then usage; fi
        session="$1"
        if ! valid_session_id "$session"; then
          printf 'workmux-worker-session: invalid session id %s\n' "$session" >&2
          exit 1
        fi
        payload="$(jq -Rs '{text: ., delivery: "queue"}')" ||
          { printf '%s\n' 'workmux-worker-session: cannot build the prompt request' >&2; exit 1; }
        "$api" api post "/api/session/$session/prompt" -d "$payload" >/dev/null ||
          { printf 'workmux-worker-session: cannot queue the prompt for %s\n' "$session" >&2; exit 1; }
        ;;
      find)
        shift
        if [ "$#" -ne 2 ]; then usage; fi
        dir="$1"
        handle="$2"
        if [ -z "$dir" ] || [ -z "$handle" ]; then
          printf '%s\n' 'workmux-worker-session: directory and handle are required' >&2
          exit 1
        fi
        encoded="$(jq -rn --arg value "$dir" '$value | @uri')" ||
          { printf '%s\n' 'workmux-worker-session: cannot encode the directory' >&2; exit 1; }
        response="$("$api" api get "/api/session?directory=$encoded&parentID=null&limit=100&order=desc" 2>/dev/null)" || exit 0
        session="$(printf '%s' "$response" | jq -r --arg handle "$handle" \
          '[.data[]? | select((.metadata.workmux.handle // "") == $handle)][0].id // empty' 2>/dev/null)" || exit 0
        if [ -z "$session" ] || ! valid_session_id "$session"; then
          exit 0
        fi
        printf '%s\n' "$session"
        ;;
      *)
        usage
        ;;
    esac
  '';
}
