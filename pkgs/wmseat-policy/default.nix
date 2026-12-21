# Removal gate in front of workmux's worktree delete. workmux creates the
# handle bookmark on the base commit; the post_create hook moves it onto the
# seat working copy so jjpush publishes the handle as the PR head. jjpush also
# records the pushed PR head in the existing workmux worktree metadata
# (workmux.worktree.<handle>.pr-head), so pre_remove still finds the PR after
# local bookmarks are cleaned. The policy queries the handle, that recorded PR
# head, and local bookmarks on the worktree's @ (covering seats created before
# the post_create hook). Every PR found must be MERGED, and an unreadable,
# unknown or gh-failed result fails closed. A scratch seat has no PR at all, so
# WMSEAT_ALLOW_REMOVE=1 unlocks only the empty union, never an OPEN or CLOSED
# PR. workmux seats have no owner or wait markers.
{
  writeShellApplication,
  coreutils,
  gh,
  git,
  jq,
  jujutsu,
}:
writeShellApplication {
  name = "wmseat-policy";
  runtimeInputs = [
    coreutils
    gh
    git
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
      local metadata_key
      local metadata_status
      local pr_head
      local common_dir
      local config_file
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

      # jjpush records the pushed PR head in workmux's existing worktree
      # metadata. Local bookmarks may already be gone after a squash merge and
      # bookmark cleanup, so keep the recorded head as a candidate. A missing
      # key is normal for plain or scratch seats; unreadable metadata fails
      # closed, and a malformed or lifecycle-reserved value is refused.
      metadata_key="workmux.worktree.$handle.pr-head"
      config_file=""
      if common_dir="$(git -C "$worktree" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" &&
        [ -f "$common_dir/config" ]; then
        config_file="$common_dir/config"
      fi
      metadata_status=0
      if [ -n "$config_file" ]; then
        pr_head="$(git config --file "$config_file" --get "$metadata_key" 2>/dev/null)" || metadata_status=$?
      else
        metadata_status=128
      fi
      if [ "$metadata_status" -eq 0 ]; then
        case "$pr_head" in
          "" | *[[:space:]]*)
            printf 'wmseat-policy: malformed PR head metadata for %s; refusing removal\n' "$handle" >&2
            exit 1
            ;;
          main | testing-* | done/*)
            printf 'wmseat-policy: unsafe PR head metadata %s for %s; refusing removal\n' "$pr_head" "$handle" >&2
            exit 1
            ;;
        esac
        add_candidate "$pr_head"
      elif [ "$metadata_status" -ne 1 ]; then
        printf 'wmseat-policy: cannot read workmux metadata in %s for %s; refusing removal\n' "$worktree" "$handle" >&2
        exit 1
      fi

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
}
