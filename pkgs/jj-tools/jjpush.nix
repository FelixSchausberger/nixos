# Push the current change and open a PR with the auto-merge label. Guards
# against pushing work that is not descended from main@origin, drops the
# empty undescribed commits a parallel session can leave between
# main@origin and @, prefers the workmux seat bookmark when no feature bookmark
# is on @ and otherwise derives one from the commit description via jj-slug,
# records the pushed head in workmux worktree metadata, optionally runs the
# repo quality checks with JJPUSH_CHECKS=1, then pushes and creates the PR.
{
  writeShellApplication,
  jujutsu,
  gh,
  git,
  coreutils,
  gnugrep,
  gnused,
  jj-slug,
  ripgrep,
}:
writeShellApplication {
  name = "jjpush";
  runtimeInputs = [
    jujutsu
    gh
    git
    coreutils
    gnugrep
    gnused
    jj-slug
    ripgrep
  ];
  text = ''
    set -euo pipefail

    # Guard: refuse to push if the current change is not descended from
    # main@origin. Checking main@origin (not the local bookmark) prevents
    # silently pushing work that diverged from the actual remote main due
    # to local bookmark drift.
    if [ -z "$(jj log --no-graph -r 'ancestors(@) & main@origin' -T 'change_id' 2>/dev/null | tr -d '[:space:]')" ]; then
      echo "Error: current change is not based on main@origin." >&2
      echo "Run 'jjwork' first to rebase onto main@origin." >&2
      echo "" >&2
      echo "Current ancestry:" >&2
      jj log --no-graph -r '@ | @-' -T 'commit_id.short() ++ " " ++ remote_bookmarks ++ " " ++ description.first_line()' 2>/dev/null >&2
      exit 1
    fi

    # Commits between main@origin and @ that no remote bookmark reaches. The
    # abandonment pass and the blocker check below must agree on this set, so
    # it is written once.
    unshipped='(main@origin..@) & ~::remote_bookmarks() & ~@'

    # Drop empty undescribed commits between main@origin and @ (leftovers
    # from parallel sessions or abandoned experiments). Pushing a bookmark
    # whose introduced commit set includes them fails with "Won't push
    # commit ... has no description", while later invocations report
    # success because the local git-ref export already mirrors the intended
    # state - nothing reaches origin and PR creation then fails confusingly.
    # Abandoning an empty commit is lossless: jj rebases descendants over it.
    # NOTE: iterate newline-separated (one ID per line via ++ "\n") with a
    # while-read loop, never `for cid in $(...)`: word splitting fuses
    # multiple IDs into one token, `jj log -r` fails on it, and errexit
    # kills the script with zero output.
    jj log --no-graph -r "$unshipped" -T 'change_id ++ "\n"' 2>/dev/null |
      while IFS= read -r cid; do
        [ -n "$cid" ] || continue
        em="$(jj log --no-graph -r "$cid" -T 'if(empty, "y", "n")' 2>/dev/null || echo n)"
        fl="$(jj log --no-graph -r "$cid" -T 'description.first_line()' 2>/dev/null || true)"
        if [ "$em" = "y" ] && { [ -z "$fl" ] || [ "$fl" = "(no description set)" ]; }; then
          jj abandon "$cid" >/dev/null 2>&1 || true
        fi
      done

    # Anything else undescribed between main@origin and @ blocks the push
    # loudly instead of leaving origin without the work while every later
    # push reports success. Process substitution (not a pipe) keeps the
    # loop in the current shell so $blockers survives it.
    blockers=""
    while IFS= read -r cid; do
      [ -n "$cid" ] || continue
      fl="$(jj log --no-graph -r "$cid" -T 'description.first_line()' 2>/dev/null || true)"
      if [ -z "$fl" ] || [ "$fl" = "(no description set)" ]; then
        blockers="$blockers $(printf %.8s "$cid")"
      fi
    done < <(jj log --no-graph -r "$unshipped" -T 'change_id ++ "\n"' 2>/dev/null)
    if [ -n "$blockers" ]; then
      echo "Error: undescribed commits remain between main@origin and @:$blockers" >&2
      echo "Describe ('jj describe -r <change> -m \"...\"') or abandon them before pushing." >&2
      exit 1
    fi

    # Resolve the workspace root through jj for the blocklist tree scan and
    # the shared workmux metadata config.
    repo_root="$(jj root)"

    # Workmux seats record their handle bookmark and published PR head in the
    # shared repository config file (workmux.worktree.<handle>.bookmark and
    # .pr-head). Read that file directly because a linked worktree's --local
    # config scope can be worktree-specific. Keep the handle bookmark as the
    # fallback PR head when @ has no feature bookmark, so a seat whose handle
    # bookmark was cleaned while empty still publishes the handle instead of
    # deriving a new name from the description. Non-colocated jj repositories
    # have no common Git config and skip this.
    handle="$(basename "$repo_root")"
    workmux_config=""
    common_dir="$(git -C "$repo_root" rev-parse --path-format=absolute --git-common-dir 2>/dev/null || true)"
    if [ -n "$common_dir" ] && [ -f "$common_dir/config" ]; then
      workmux_config="$common_dir/config"
    fi
    seat_bookmark=""
    if [ -n "$workmux_config" ] && git config --file "$workmux_config" --get "workmux.worktree.$handle.bookmark" >/dev/null 2>&1; then
      seat_bookmark="$(git config --file "$workmux_config" --get "workmux.worktree.$handle.bookmark" 2>/dev/null || true)"
      if [ -n "$seat_bookmark" ] && ! printf '%s' "$seat_bookmark" | grep -qE '^[a-zA-Z0-9][a-zA-Z0-9/._-]*$'; then
        seat_bookmark=""
      fi
      case "$seat_bookmark" in
        main | testing-* | done/*) seat_bookmark="" ;;
      esac
    fi

    # Prefer the feature bookmark on the change being pushed. Reusing the
    # nearest bookmarked ancestor silently re-pushed an unrelated PR when two
    # concerns were stacked; only an empty working copy may borrow its parent's
    # bookmark, because it is squashed into that commit below. The main
    # bookmark is excluded (it sits on the parent after a rebase), and
    # testing-* never leaves the host: comin reads it from the colocated
    # checkout (modules/system/comin.nix), a forge copy has no consumer, and
    # jjtest parks the bookmark exactly on the commit under review - a head
    # reused from there shadows the change (observed on #653 and #661, both
    # PRs carried testing-m920q as their head). done/* marks a finished seat's
    # working copy: a follow-up in a done-marked seat must derive a feature
    # name instead of publishing the lifecycle name as the PR head.
    #
    # The name template ends with an explicit newline: a bookmark whose local
    # and remote targets differ renders one entry per target, and without the
    # separator `head -1` takes their concatenation. That showed up as a
    # doubled bookmark name which matched nothing, so a re-push after a
    # rewrite (the normal amend-and-push cycle) failed in the push step.
    wc_empty="$(jj log --no-graph -r '@' -T 'if(empty, "true", "false")' 2>/dev/null | tr -d '[:space:]')"
    bookmark="$(jj bookmark list -r '@ & bookmarks() & ~bookmarks("main") & ~bookmarks("testing-*") & ~bookmarks("done/*")' -T 'name ++ "\n"' 2>/dev/null | head -1 | tr -d '[:space:]')"
    if [ -z "$bookmark" ] && [ "$wc_empty" = "true" ]; then
      bookmark="$(jj bookmark list -r '@- & bookmarks() & ~bookmarks("main") & ~bookmarks("testing-*") & ~bookmarks("done/*")' -T 'name ++ "\n"' 2>/dev/null | head -1 | tr -d '[:space:]')"
      if [ -n "$bookmark" ]; then
        jj squash 2>/dev/null || true
      fi
    fi

    if [ -z "$bookmark" ] && [ "$wc_empty" = "false" ] && [ -n "$seat_bookmark" ]; then
      # Only move or create the seat bookmark when it is absent or already on
      # @'s history; an unrelated bookmark is left untouched.
      if [ -z "$(jj log --no-graph -r "bookmarks(exact:\"$seat_bookmark\") & ~::@" -T 'commit_id ++ "\n"' 2>/dev/null)" ]; then
        jj bookmark set "$seat_bookmark" -r @
        bookmark="$seat_bookmark"
        echo "Using workmux seat bookmark: $seat_bookmark"
      fi
    fi

    if [ -z "$bookmark" ]; then
      # No feature bookmark — auto-create one from the commit description's
      # first line. Resolve @ via change_id so the description is read from
      # the actual change even when @ is an empty working copy.
      change_id="$(jj log --no-graph -r '@' -T 'change_id' 2>/dev/null | tr -d '[:space:]')"
      first_line="$(jj log --no-graph -r "$change_id" -T 'description.first_line()' 2>/dev/null)"
      if [ -z "$first_line" ] || [ "$first_line" = "working copy" ]; then
        echo "No commit message set. Use 'jj describe' or 'jjdescribe' first." >&2
        exit 1
      fi

      # "feat: add widget" → "feat/add-widget" (shared jj-slug helper)
      bookmark="$(jj-slug "$first_line")"
      if ! printf '%s' "$bookmark" | grep -qE '^[a-zA-Z0-9][a-zA-Z0-9/._-]*$'; then
        printf "Invalid bookmark name: '%s'. Set manually with 'jj bookmark set <name>'.\n" "$bookmark" >&2
        exit 1
      fi
      jj bookmark set "$bookmark"
      echo "Auto-created bookmark: $bookmark"
    fi

    # Conventional-commit shape: jj runs no git hooks, so the commit-msg prek
    # hook never fires for this workflow. jjpush is the only place it can run
    # before the message becomes public as the PR title.
    commit_msg="$(mktemp)"
    jj log --no-graph -r "$bookmark" -T 'description' >"$commit_msg"
    if ! "$repo_root/tools/scripts/validate-commit-msg.sh" "$commit_msg"; then
      rm -f "$commit_msg"
      exit 1
    fi
    rm -f "$commit_msg"

    # The full quality pass is opt-in: a jj secondary workspace has no .git
    # for prek to read, CI enforces both checks, and the commit-message
    # validation above plus the blocklist gate below are the gates that must
    # run before the branch becomes public. JJPUSH_CHECKS=1 runs the local
    # pass as well.
    if [ "''${JJPUSH_CHECKS:-0}" = "1" ]; then
      echo "Running pre-push quality checks (JJPUSH_CHECKS=1; CI enforces)..."
      nix fmt || echo "warning: nix fmt reported an error" >&2
      prek run --all-files || echo "warning: prek reported findings; fix them before the PR can merge" >&2
    fi

    # The blocklist gates the push. This is the last point before jj makes a
    # branch public, and CI only sees the content after it is already on the
    # forge. jj has no hook support, so prek's pre-commit stage is advisory
    # here; this call is the enforcement. A filename, a commit description, an
    # author or committer identity, and the pushed bookmark name are all as
    # public as file contents once the push lands, so the tree (contents and
    # paths), the commit metadata and the bookmark are all scanned.
    blocklist="$repo_root/tools/scripts/forbid-corporate-strings.sh"
    if [ ! -x "$blocklist" ]; then
      echo "Error: $blocklist is missing; refusing to push unscanned work." >&2
      exit 1
    fi
    text_file="$(mktemp)"
    trap 'rm -f "$text_file"' EXIT
    jj log --no-graph -r 'main@origin..@' -T 'description ++ "\n" ++ author.name() ++ "\n" ++ author.email() ++ "\n" ++ committer.name() ++ "\n" ++ committer.email() ++ "\n"' >"$text_file"
    printf '%s\n' "$bookmark" >>"$text_file"
    "$blocklist" --text "$text_file"
    (cd "$repo_root" && "$blocklist")

    # Push changes (track the remote branch first if needed). Scoped to the
    # PR bookmark: the bare default (remote_bookmarks(remote)..@) also walks
    # every tracked bookmark whose target differs from the remote, which is
    # how a locally re-created testing-* bookmark rode to the forge (#661).
    # Deletions are not part of a normal push (they need --deleted), so the
    # previous call never carried them and this scoped one does not either;
    # branch deletions are explicit ops (jjtest's stray-copy cleanup uses
    # --deleted deliberately).
    echo "Pushing changes..."
    jj bookmark track "$bookmark" --remote=origin 2>/dev/null || true
    if ! jj git push --bookmark "$bookmark"; then
      echo "Failed to push changes" >&2
      exit 1
    fi

    # Persist the published PR head in existing workmux worktree metadata so a
    # legacy seat can still verify the merged PR after local bookmark cleanup.
    # Plain repositories and Rookery workspaces have no such metadata and skip
    # this.
    if [ -n "$workmux_config" ] && git config --file "$workmux_config" --get "workmux.worktree.$handle.bookmark" >/dev/null 2>&1; then
      if ! git config --file "$workmux_config" "workmux.worktree.$handle.pr-head" "$bookmark"; then
        echo "Failed to record workmux PR head metadata for seat '$handle'" >&2
        exit 1
      fi
    fi

    # Create PR with auto-merge label. Title/body come from the bookmarked
    # commit's description instead of gh's --fill, which computes defaults
    # via git log and can fail outright (observed: doubled-branch argument
    # on long bookmark names).
    #
    # gh resolves the repository from the git checkout unless told otherwise,
    # and a jj secondary workspace has no .git. Derive owner/repo from the
    # origin remote so PR creation works there too.
    if [ -z "''${GH_REPO:-}" ]; then
      remote_url="$(jj git remote list 2>/dev/null | sed -n 's/^origin[[:space:]]\{1,\}//p')"
      GH_REPO="$(printf '%s' "$remote_url" | sed -E 's#\.git$##; s#^.*[:/]([^/]+/[^/]+)$#\1#')"
      export GH_REPO
    fi
    echo ""
    echo "Creating pull request with auto-merge..."
    pr_title="$(jj log --no-graph -r "$bookmark" -T 'description.first_line()' 2>/dev/null)"
    pr_body="$(jj log --no-graph -r "$bookmark" -T 'description' 2>/dev/null | tail -n +2 | sed '/./,$!d')"
    [ -n "$pr_body" ] || pr_body="$pr_title"
    if ! gh pr create --label auto-merge --head "$bookmark" --title "$pr_title" --body "$pr_body"; then
      # Re-run after a force-push: the branch may already have an open PR,
      # which is success (the push above updated it).
      if gh pr view "$bookmark" --json state --jq 'select(.state == "OPEN")' >/dev/null 2>&1; then
        echo "PR already open for $bookmark - pushed update"
      else
        echo "Failed to create PR" >&2
        echo "   You may need to create it manually"
        exit 1
      fi
    fi

    echo ""
    echo "Pull request created successfully!"
    echo ""
    echo "CI pipeline will run automatically"
    echo "PR will auto-merge when all checks pass"
    echo ""
    echo "View PR status:"
    echo "  gh pr view --web"
    echo ""
  '';
}
