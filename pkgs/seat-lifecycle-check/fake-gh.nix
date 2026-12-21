# Deterministic gh stub for the seat lifecycle checks: records every call,
# serves `pr list` states from per-head JSON files under $FAKE_GH_STATE, and
# fails on request. No network or real forge is touched.
{
  writeShellScriptBin,
  coreutils,
}:
writeShellScriptBin "gh" ''
  set -euo pipefail

  log="''${FAKE_GH_LOG:-}"
  if [ -n "$log" ]; then
    {
      printf 'gh'
      for arg in "$@"; do
        printf ' %s' "$arg"
      done
      printf '\n'
    } >>"$log"
  fi

  if [ "''${FAKE_GH_FAIL:-0}" = 1 ]; then
    printf '%s\n' 'simulated gh failure' >&2
    exit 1
  fi

  if [ "$#" -lt 2 ] || [ "$1" != pr ]; then
    printf 'fake gh: unexpected arguments:' >&2
    printf ' %s' "$@" >&2
    printf '\n' >&2
    exit 2
  fi
  shift
  action="$1"
  shift

  case "$action" in
    list)
      pr_head=""
      while [ "$#" -gt 0 ]; do
        case "$1" in
          --head=*) pr_head="''${1#--head=}" ;;
          --head)
            shift
            pr_head="''${1-}"
            ;;
        esac
        shift || true
      done
      if [ -n "''${FAKE_GH_FAIL_HEAD:-}" ] && [ "$FAKE_GH_FAIL_HEAD" = "$pr_head" ]; then
        printf 'simulated gh failure for %s\n' "$pr_head" >&2
        exit 1
      fi
      key="$(printf '%s' "$pr_head" | ${coreutils}/bin/tr '/.' '__')"
      file="''${FAKE_GH_STATE:?}/$key.json"
      if [ -f "$file" ]; then
        ${coreutils}/bin/cat "$file"
      else
        printf '[]'
      fi
      ;;
    create)
      if [ "''${FAKE_GH_FAIL_CREATE:-0}" = 1 ]; then
        printf '%s\n' 'simulated gh pr create failure' >&2
        exit 1
      fi
      printf 'https://github.com/example/repo/pull/1\n'
      ;;
    view)
      printf '{"state":"OPEN"}\n'
      ;;
    *)
      printf 'fake gh: unexpected pr action %s\n' "$action" >&2
      exit 2
      ;;
  esac
''
