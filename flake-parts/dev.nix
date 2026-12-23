{
  self,
  inputs,
  ...
}: {
  perSystem = {
    pkgs,
    system,
    ...
  }: let
    # A jj secondary workspace has no .git, so git-based tooling cannot find a
    # repository. This wrapper gives prek a throwaway repository whose index
    # mirrors the workspace, leaving the primary checkout's index and jj state
    # untouched. `prek install` is a no-op in a workspace: jj does not use git
    # hooks; hooks run via prek/jjpush/CI.
    prekJj = pkgs.writeShellApplication {
      name = "prek";
      runtimeInputs = [pkgs.git pkgs.coreutils];
      text = ''
        set -euo pipefail
        if [ -d .jj ] && [ ! -e .git ]; then
          case "''${1:-}" in
            install | uninstall)
              echo "prek: jj workspace has no .git; skipping '$1' (jj does not use git hooks)" >&2
              exit 0
              ;;
          esac
          cache="''${XDG_CACHE_HOME:-$HOME/.cache}/prek-jj/$(printf '%s' "$PWD" | md5sum | cut -c1-16)"
          mkdir -p "$(dirname "$cache")"
          [ -d "$cache" ] || GIT_DIR="$cache" git init -q
          export GIT_DIR="$cache" GIT_WORK_TREE="$PWD"
          # Refresh the workspace-local index so `git ls-files` sees the tree.
          git add -A >/dev/null 2>&1 || true
        fi
        exec ${pkgs.prek}/bin/prek "$@"
      '';
    };

    # Fake shared OpenCode package for the workmux checks: the api CLI records
    # calls and request payloads and serves canned session responses from
    # files, while the native client records its arguments and whether status
    # reporting was disabled. No check touches a live server or session.
    fakeOpencodeCli = pkgs.writeShellScriptBin "opencode" ''
      set -euo pipefail
      {
        printf 'call:'
        printf ' %s' "$@"
        printf '\n'
      } >> "$FAKE_OPENCODE_LOG"
      case "''${2-}" in
        post)
          case "''${3-}" in
            /api/session)
              printf '%s' "''${5-}" > "$FAKE_OPENCODE_CREATE_PAYLOAD"
              if [ "''${FAKE_OPENCODE_FAIL:-}" = create ]; then exit 1; fi
              printf '{"data":{"id":"%s"}}\n' "''${FAKE_OPENCODE_SESSION:-ses_worker1}"
              ;;
            /api/session/*/prompt)
              printf '%s' "''${5-}" > "$FAKE_OPENCODE_PROMPT_PAYLOAD"
              if [ "''${FAKE_OPENCODE_FAIL:-}" = prompt ]; then exit 1; fi
              ;;
            *)
              printf 'unexpected fake opencode post path %s\n' "''${3-}" >&2
              exit 1
              ;;
          esac
          ;;
        get)
          case "''${3-}" in
            /api/session\?*)
              if [ "''${FAKE_OPENCODE_FAIL:-}" = get ]; then exit 1; fi
              cat "$FAKE_OPENCODE_SESSIONS"
              ;;
            *)
              printf 'unexpected fake opencode get path %s\n' "''${3-}" >&2
              exit 1
              ;;
          esac
          ;;
        *)
          printf 'unexpected fake opencode call %s %s\n' "''${2-}" "''${3-}" >&2
          exit 1
          ;;
      esac
    '';

    fakeOpencodeNative = pkgs.writeShellScriptBin "opencode-native" ''
      set -euo pipefail
      {
        printf 'native:'
        printf ' %s' "$@"
        printf '\n'
        printf 'disable_status=%s\n' "''${OPENCODE_WORKMUX_DISABLE_STATUS-unset}"
      } >> "$FAKE_OPENCODE_NATIVE_LOG"
    '';

    fakeOpencodePackage = pkgs.runCommand "fake-opencode" {} ''
      mkdir -p $out/bin
      ln -s ${fakeOpencodeCli}/bin/opencode $out/bin/opencode
      ln -s ${fakeOpencodeNative}/bin/opencode-native $out/bin/opencode-native
    '';

    # No host selects COSMIC, so neither its system module nor the home tree
    # would otherwise be evaluated. Build the synthetic system's toplevel path,
    # the home activation package, a cosmic home option and the local clipboard
    # applet so a stale option or package breaks CI instead of the first host
    # that enables COSMIC.
    cosmicEval = inputs.nixpkgs.lib.nixosSystem {
      specialArgs = {
        inherit inputs;
        hostConfig = {
          hostName = "cosmic-eval";
          user = inputs.self.lib.user;
          isGui = true;
          wms = ["cosmic"];
        };
      };
      modules = [
        inputs.impermanence.nixosModules.impermanence
        inputs.home-manager.nixosModules.default
        ../modules/system/wm/cosmic.nix
        {
          nixpkgs.hostPlatform = system;
          networking.hostName = "cosmic-eval";
          fileSystems."/" = {
            device = "/dev/null";
            fsType = "ext4";
          };
          boot.loader.grub.enable = false;
          system.stateVersion = "26.11";
          users.groups.${inputs.self.lib.user} = {};
          users.users.${inputs.self.lib.user} = {
            isNormalUser = true;
            group = inputs.self.lib.user;
          };

          # The COSMIC home tree is imported by a host only when its wms list
          # contains cosmic, and no host does. Evaluate it here so a broken
          # cosmic-manager option or a shared-module drift breaks the check
          # rather than the first host that selects COSMIC.
          home-manager = {
            useGlobalPkgs = true;
            useUserPackages = true;
            extraSpecialArgs = {
              inherit inputs;
              hostConfig = {
                hostName = "cosmic-eval";
                user = inputs.self.lib.user;
                isGui = true;
                wms = ["cosmic"];
              };
            };
            users.${inputs.self.lib.user} = {
              home.username = inputs.self.lib.user;
              home.homeDirectory = "/home/${inputs.self.lib.user}";
              home.stateVersion = "26.11";
              imports = [../modules/home/wm/cosmic];
            };
          };
        }
      ];
    };
  in {
    checks =
      (inputs.namaka.lib.load {
        src = ../tests;
        inputs = {
          namaka = inputs.namaka.lib;
          flake = self;
        };
      })
      // {
        # The agent rules are the highest-risk config surface: assert the
        # rendered worker/orchestrator/design-auditor policies for the workmux
        # workflow, not just the source text.
        opencode-permissions = let
          home = inputs.self.nixosConfigurations.desktop.config.home-manager.users.${inputs.self.lib.user};
        in
          pkgs.callPackage ../pkgs/opencode-permissions-check {
            worker = home.xdg.configFile."opencode/agents/worker.md".source;
            orchestrator = home.xdg.configFile."opencode/agents/orchestrator.md".source;
            designAuditor = home.xdg.configFile."opencode/agents/design-auditor.md".source;
            config = home.xdg.configFile."opencode/opencode.jsonc".source;
          };

        # The client-side workmux status plugin must report the OpenCode
        # session id with its hooks, keep bridging REX_BLOCK to its child
        # workmux calls so active server sessions survive pane closure, carry
        # the owning orchestrator session id for completion wakes, count active
        # worker sessions owned by the current root through session metadata,
        # report `working_workers` on both hook types, and map the on-demand
        # worker attach env to workmux's upstream status-disable env so an
        # opened background worker view adds no agent row.
        workmux-status-plugin = let
          plugin = inputs.self.nixosConfigurations.hp-probook-wsl.config.home-manager.users.${inputs.self.lib.user}.xdg.configFile."opencode/workmux-status".source;
        in
          pkgs.runCommand "workmux-status-plugin-check" {
            nativeBuildInputs = [pkgs.gnugrep];
          } ''
            grep -q 'session_id: sessionID' ${plugin}/tui.ts
            grep -q 'owner_session_id: owner' ${plugin}/tui.ts
            grep -q 'working_workers: workingWorkers' ${plugin}/tui.ts
            grep -q 'metadata.workmux.owner' ${plugin}/tui.ts
            grep -q 'sessionInfoCache' ${plugin}/tui.ts
            grep -q 'workingWorkers !== reportedWorkers' ${plugin}/tui.ts
            grep -q 'OPENCODE_WORKMUX_ORCHESTRATOR_SESSION_ID' ${plugin}/tui.ts
            grep -q 'REX_BLOCK: process.env.OPENCODE_REX_BLOCK' ${plugin}/tui.ts
            grep -q 'currentSessionID()' ${plugin}/tui.ts
            grep -q 'OPENCODE_WORKMUX_DISABLE_STATUS' ${plugin}/tui.ts
            grep -q 'WORKMUX_DISABLE_SET_WINDOW_STATUS: "1"' ${plugin}/tui.ts
            touch $out
          '';

        # The server workflow plugin must keep the role-title subscription and
        # sweep, and the prompt hook that guards a new orchestrator session
        # against a dirty or stale primary checkout.
        opencode-workflow-plugin = let
          plugin = ../modules/home/tui/ai-assistants/opencode/workflow-plugin;
        in
          pkgs.runCommand "opencode-workflow-plugin-check" {
            nativeBuildInputs = [pkgs.gnugrep];
          } ''
            grep -q '"exports"' ${plugin}/package.json
            grep -q 'Plugin.define' ${plugin}/index.ts
            grep -q 'id: "fleet.workflow"' ${plugin}/index.ts
            grep -q 'session.hook("prompt"' ${plugin}/index.ts
            grep -q 'session.created' ${plugin}/index.ts
            grep -q 'session.agent.selected' ${plugin}/index.ts
            grep -q 'session.renamed' ${plugin}/index.ts
            grep -q '"o: "' ${plugin}/index.ts
            grep -q '"w: "' ${plugin}/index.ts
            grep -q 'parentID: null' ${plugin}/index.ts
            grep -q 'ctx.options.jj' ${plugin}/index.ts
            grep -q '"git", "fetch"' ${plugin}/index.ts
            grep -q '"new", "main@origin"' ${plugin}/index.ts
            grep -q 'main@origin..@-' ${plugin}/index.ts
            touch $out
          '';

        # The completion wake helper queues one prompt to the owning
        # orchestrator session through the server prompt API and stays quiet
        # for missing, malformed or self owner ids. A fake client records the
        # calls, so the check never touches a live OpenCode session.
        workmux-completion-wake = let
          fakeOpenCode = pkgs.writeShellScriptBin "opencode" ''
            set -euo pipefail
            {
              printf 'call:'
              printf ' %s' "$@"
              printf '\n'
            } >> "$FAKE_OPENCODE_LOG"
            case "''${FAKE_OPENCODE_MODE:-ok}" in
              fail) exit 1 ;;
              hang) sleep 5 ;;
            esac
          '';
          wake = pkgs.callPackage ../pkgs/workmux-completion-wake {
            opencode = fakeOpenCode;
          };
        in
          pkgs.runCommand "workmux-completion-wake-check" {} ''
            set -euo pipefail
            export FAKE_OPENCODE_LOG="$TMPDIR/calls"
            : > "$FAKE_OPENCODE_LOG"
            wake=${wake}/bin/workmux-completion-wake

            "$wake" ses_owner1 ses_worker1 /home/u/.local/share/wmseat/nixos/task-a wm-task-a
            test "$(grep -c '^call:' "$FAKE_OPENCODE_LOG")" -eq 1
            grep -q 'api post /api/session/ses_owner1/prompt -d' "$FAKE_OPENCODE_LOG"
            grep -q '"delivery": "queue"' "$FAKE_OPENCODE_LOG"
            grep -q 'Worker seat task-a reached done.' "$FAKE_OPENCODE_LOG"
            grep -q 'REVIEW.md in /home/u/.local/share/wmseat/nixos/task-a' "$FAKE_OPENCODE_LOG"

            "$wake" ses_owner1 "" "" wm-task-b
            grep -q 'Worker seat task-b reached done.' "$FAKE_OPENCODE_LOG"

            : > "$FAKE_OPENCODE_LOG"
            "$wake" "" ses_worker1 /w wm-w
            "$wake" not-a-session ses_worker1 /w wm-w
            "$wake" ses_bad-id ses_worker1 /w wm-w
            "$wake" ses_owner1 ses_owner1 /w wm-w
            test ! -s "$FAKE_OPENCODE_LOG"

            if FAKE_OPENCODE_MODE=fail "$wake" ses_owner1 ses_worker1 /w wm-w 2>/dev/null; then
              echo 'FAIL: helper accepted a failed API call' >&2
              exit 1
            fi
            : > "$FAKE_OPENCODE_LOG"
            start=$(${pkgs.coreutils}/bin/date +%s)
            if FAKE_OPENCODE_MODE=hang "$wake" ses_owner1 ses_worker1 /w wm-w 2>/dev/null; then
              echo 'FAIL: helper accepted a timed-out API call' >&2
              exit 1
            fi
            elapsed=$(( $(${pkgs.coreutils}/bin/date +%s) - start ))
            test "$elapsed" -le 4
            touch $out
          '';

        # Shared worker session helper: create/queue/find payload contract and
        # failure modes against a fake opencode client and scratch directories.
        workmux-worker-session = let
          sessionHelper = pkgs.callPackage ../pkgs/workmux-worker-session {
            opencode = fakeOpencodePackage;
          };
        in
          pkgs.runCommand "workmux-worker-session-check" {
            nativeBuildInputs = [
              pkgs.bash
              pkgs.coreutils
              pkgs.gnugrep
              pkgs.jq
            ];
          } ''
            set -euo pipefail
            fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
            export HOME="$TMPDIR/home"
            mkdir -p "$HOME" "$TMPDIR/worktree-a"
            export FAKE_OPENCODE_LOG="$TMPDIR/opencode.log"
            export FAKE_OPENCODE_CREATE_PAYLOAD="$TMPDIR/create.json"
            export FAKE_OPENCODE_PROMPT_PAYLOAD="$TMPDIR/prompt.json"
            export FAKE_OPENCODE_NATIVE_LOG="$TMPDIR/native.log"
            export FAKE_OPENCODE_SESSIONS="$TMPDIR/sessions.json"
            : > "$FAKE_OPENCODE_LOG"
            : > "$FAKE_OPENCODE_NATIVE_LOG"
            helper=${sessionHelper}/bin/workmux-worker-session

            session="$("$helper" create "$TMPDIR/worktree-a" task-a)"
            test "$session" = ses_worker1 || fail 'create returned the wrong session id'
            jq -e --arg dir "$TMPDIR/worktree-a" \
              '.location.directory == $dir and .agent == "worker" and .title == "task-a" and .metadata == null' \
              "$FAKE_OPENCODE_CREATE_PAYLOAD" >/dev/null || fail 'basic create payload mismatch'

            FAKE_OPENCODE_SESSION=ses_worker2 "$helper" create "$TMPDIR/worktree-a" task-b ses_owner task-b > "$TMPDIR/session.out"
            test "$(cat "$TMPDIR/session.out")" = ses_worker2 || fail 'spawn create session id mismatch'
            jq -e '.metadata.workmux.owner == "ses_owner" and .metadata.workmux.handle == "task-b"' \
              "$FAKE_OPENCODE_CREATE_PAYLOAD" >/dev/null || fail 'spawn create metadata mismatch'

            : > "$FAKE_OPENCODE_LOG"
            if "$helper" create "$TMPDIR/worktree-a" task-c badowner task-c 2>/dev/null; then
              fail 'create accepted an invalid owner'
            fi
            test ! -s "$FAKE_OPENCODE_LOG" || fail 'create called the API for an invalid owner'

            printf 'line one\nline two\n' | "$helper" queue ses_worker1
            jq -e '.text == "line one\nline two\n" and .delivery == "queue"' \
              "$FAKE_OPENCODE_PROMPT_PAYLOAD" >/dev/null || fail 'queue payload mismatch'
            grep -q '^call: api post /api/session/ses_worker1/prompt -d ' "$FAKE_OPENCODE_LOG" ||
              fail 'queue did not post to the prompt endpoint'

            printf '%s\n' '{"data":[{"id":"ses_other","metadata":{"workmux":{"handle":"task-other"}}},{"id":"ses_worker2","metadata":{"workmux":{"owner":"ses_owner","handle":"task-b"}}}]}' > "$FAKE_OPENCODE_SESSIONS"
            found="$("$helper" find "$TMPDIR/worktree-a" task-b)"
            test "$found" = ses_worker2 || fail 'find did not select the matching metadata handle'
            grep -q 'api get /api/session?directory=' "$FAKE_OPENCODE_LOG" || fail 'find did not query by directory'
            grep -q 'parentID=null' "$FAKE_OPENCODE_LOG" || fail 'find did not restrict to root sessions'

            found="$("$helper" find "$TMPDIR/worktree-a" missing)"
            test -z "$found" || fail 'find matched an unrelated session'
            found="$(FAKE_OPENCODE_FAIL=get "$helper" find "$TMPDIR/worktree-a" task-b)"
            test -z "$found" || fail 'find did not fall back quietly on API failure'

            if FAKE_OPENCODE_FAIL=create "$helper" create "$TMPDIR/worktree-a" task-a 2>/dev/null; then
              fail 'create accepted an API failure'
            fi
            if printf x | FAKE_OPENCODE_FAIL=prompt "$helper" queue ses_worker1 2>/dev/null; then
              fail 'queue accepted an API failure'
            fi
            touch $out
          '';

        # Native worker wrapper: prompt mode creates/queues and attaches; the
        # no-prompt path attaches to a matching seat worker session and exports
        # OPENCODE_WORKMUX_DISABLE_STATUS, otherwise passes through unchanged.
        opencode-native-worker = let
          sessionHelper = pkgs.callPackage ../pkgs/workmux-worker-session {
            opencode = fakeOpencodePackage;
          };
          nativeWorker = pkgs.callPackage ../pkgs/opencode-native-worker {
            opencode = fakeOpencodePackage;
            workerSession = sessionHelper;
          };
        in
          pkgs.runCommand "opencode-native-worker-check" {
            nativeBuildInputs = [
              pkgs.bash
              pkgs.coreutils
              pkgs.gnugrep
              pkgs.jq
            ];
          } ''
            set -euo pipefail
            fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
            export HOME="$TMPDIR/home"
            mkdir -p "$HOME" "$TMPDIR/seat-a"
            export FAKE_OPENCODE_LOG="$TMPDIR/opencode.log"
            export FAKE_OPENCODE_CREATE_PAYLOAD="$TMPDIR/create.json"
            export FAKE_OPENCODE_PROMPT_PAYLOAD="$TMPDIR/prompt.json"
            export FAKE_OPENCODE_NATIVE_LOG="$TMPDIR/native.log"
            export FAKE_OPENCODE_SESSIONS="$TMPDIR/sessions.json"
            : > "$FAKE_OPENCODE_LOG"
            : > "$FAKE_OPENCODE_NATIVE_LOG"
            worker=${nativeWorker}/bin/opencode-native-worker
            cd "$TMPDIR/seat-a"
            seat_dir="$(${pkgs.coreutils}/bin/pwd -P)"

            printf '%s\n' '{"data":[{"id":"ses_worker1","metadata":{"workmux":{"owner":"ses_owner","handle":"seat-a"}}}]}' > "$FAKE_OPENCODE_SESSIONS"
            "$worker"
            grep -q '^native: --session ses_worker1$' "$FAKE_OPENCODE_NATIVE_LOG" ||
              fail 'attach did not use the matching seat session'
            grep -q '^disable_status=1$' "$FAKE_OPENCODE_NATIVE_LOG" ||
              fail 'attach did not export OPENCODE_WORKMUX_DISABLE_STATUS=1'

            printf '%s\n' '{"data":[]}' > "$FAKE_OPENCODE_SESSIONS"
            : > "$FAKE_OPENCODE_NATIVE_LOG"
            "$worker" --extra
            grep -q '^native: --extra$' "$FAKE_OPENCODE_NATIVE_LOG" ||
              fail 'no-session path did not pass arguments through'
            grep -q '^disable_status=unset$' "$FAKE_OPENCODE_NATIVE_LOG" ||
              fail 'no-session path set disable status'

            : > "$FAKE_OPENCODE_NATIVE_LOG"
            : > "$FAKE_OPENCODE_LOG"
            "$worker" --prompt "do the task"
            grep -q '^call: api post /api/session -d ' "$FAKE_OPENCODE_LOG" ||
              fail 'prompt mode did not create the session'
            jq -e --arg dir "$seat_dir" \
              '.location.directory == $dir and .agent == "worker" and .title == "seat-a"' \
              "$FAKE_OPENCODE_CREATE_PAYLOAD" >/dev/null || fail 'prompt mode create payload mismatch'
            jq -e '.text == "do the task" and .delivery == "queue"' \
              "$FAKE_OPENCODE_PROMPT_PAYLOAD" >/dev/null || fail 'prompt mode queue payload mismatch'
            grep -q '^native: --session ses_worker1$' "$FAKE_OPENCODE_NATIVE_LOG" ||
              fail 'prompt mode did not attach to the new session'
            grep -q '^disable_status=unset$' "$FAKE_OPENCODE_NATIVE_LOG" ||
              fail 'prompt mode unexpectedly disabled status'

            if FAKE_OPENCODE_FAIL=create "$worker" --prompt x 2>"$TMPDIR/create.err"; then
              fail 'prompt mode accepted a create failure'
            fi
            grep -q 'cannot create the worker session' "$TMPDIR/create.err" ||
              fail 'prompt mode did not name the create failure'
            touch $out
          '';

        # Fleet workmux wrapper: spawn provisions headless, creates metadata
        # session and queues; plain send queues to a matching worker session;
        # options, misses and other commands pass through to patched workmux.
        workmux-wrapper = let
          sessionHelper = pkgs.callPackage ../pkgs/workmux-worker-session {
            opencode = fakeOpencodePackage;
          };
          fakeWorkmux = pkgs.writeShellScriptBin "workmux" ''
            set -euo pipefail
            {
              printf 'workmux:'
              printf ' %s' "$@"
              printf '\n'
            } >> "$FAKE_WORKMUX_LOG"
            case "''${1-}" in
              add)
                printf '{"schema_version":1,"handle":"task-a","branch":"task-a","worktree_path":"%s","working_directory":"%s"}\n' "$FAKE_WORKTREE" "$FAKE_WORKTREE"
                ;;
              path)
                if [ "''${2-}" = task-a ]; then
                  printf '%s\n' "$FAKE_WORKTREE"
                else
                  exit 1
                fi
                ;;
              *)
                exit 0
                ;;
            esac
          '';
          wrapper = pkgs.callPackage ../pkgs/workmux-wrapper {
            workmux = fakeWorkmux;
            workerSession = sessionHelper;
            activeAgentSessions = pkgs.writeShellScriptBin "workmux-active-sessions" "exit 1";
            completionWake = pkgs.writeShellScriptBin "workmux-completion-wake" "exit 1";
          };
        in
          pkgs.runCommand "workmux-wrapper-check" {
            nativeBuildInputs = [
              pkgs.bash
              pkgs.coreutils
              pkgs.gnugrep
              pkgs.jq
            ];
          } ''
            set -euo pipefail
            fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
            export HOME="$TMPDIR/home"
            mkdir -p "$HOME" "$TMPDIR/worktree-a" "$TMPDIR/state-empty"
            export FAKE_OPENCODE_LOG="$TMPDIR/opencode.log"
            export FAKE_OPENCODE_CREATE_PAYLOAD="$TMPDIR/create.json"
            export FAKE_OPENCODE_PROMPT_PAYLOAD="$TMPDIR/prompt.json"
            export FAKE_OPENCODE_NATIVE_LOG="$TMPDIR/native.log"
            export FAKE_OPENCODE_SESSIONS="$TMPDIR/sessions.json"
            export FAKE_WORKMUX_LOG="$TMPDIR/workmux.log"
            export FAKE_WORKTREE="$TMPDIR/worktree-a"
            : > "$FAKE_OPENCODE_LOG"
            : > "$FAKE_WORKMUX_LOG"
            : > "$FAKE_OPENCODE_NATIVE_LOG"
            printf '%s\n' '{"data":[]}' > "$FAKE_OPENCODE_SESSIONS"
            printf '%s\n' 'brief body' > "$TMPDIR/brief.md"
            export REX_BLOCK=block:1
            export OPENCODE_SESSION_ID=ses_owner
            wrapper=${wrapper}/bin/workmux

            "$wrapper" spawn task-a --base main@origin --prompt-file "$TMPDIR/brief.md" > "$TMPDIR/spawn.out"
            grep -q '^workmux: add task-a --headless --json --base main@origin$' "$FAKE_WORKMUX_LOG" ||
              fail 'spawn did not provision a headless json seat'
            jq -e --arg dir "$FAKE_WORKTREE" \
              '.location.directory == $dir and .agent == "worker" and .title == "task-a" and .metadata.workmux.owner == "ses_owner" and .metadata.workmux.handle == "task-a"' \
              "$FAKE_OPENCODE_CREATE_PAYLOAD" >/dev/null || fail 'spawn session payload mismatch'
            grep -q '^call: api post /api/session/ses_worker1/prompt -d ' "$FAKE_OPENCODE_LOG" ||
              fail 'spawn did not queue the brief'
            jq -e '.text == "brief body\n" and .delivery == "queue"' \
              "$FAKE_OPENCODE_PROMPT_PAYLOAD" >/dev/null || fail 'spawn brief payload mismatch'
            test ! -s "$FAKE_OPENCODE_NATIVE_LOG" || fail 'spawn attached a TUI client'
            grep -q '^workmux spawn: task-a ready at ' "$TMPDIR/spawn.out" ||
              fail 'spawn did not report the handle and worktree'

            : > "$FAKE_WORKMUX_LOG"
            if env -u OPENCODE_SESSION_ID "$wrapper" spawn task-a --base main@origin --prompt-file "$TMPDIR/brief.md" 2>"$TMPDIR/spawn-no-owner.err"; then
              fail 'spawn accepted a missing owner session'
            fi
            test ! -s "$FAKE_WORKMUX_LOG" || fail 'spawn provisioned without an owner session'
            grep -q 'OPENCODE_SESSION_ID is required' "$TMPDIR/spawn-no-owner.err" ||
              fail 'spawn no-owner error is unclear'
            if "$wrapper" spawn task-a --base main@origin --prompt-file "$TMPDIR/missing.md" 2>"$TMPDIR/spawn-no-brief.err"; then
              fail 'spawn accepted an unreadable brief'
            fi
            test ! -s "$FAKE_WORKMUX_LOG" || fail 'spawn provisioned without a readable brief'
            grep -q 'not a readable file' "$TMPDIR/spawn-no-brief.err" ||
              fail 'spawn unreadable-brief error is unclear'

            printf '%s\n' '{"data":[{"id":"ses_worker1","metadata":{"workmux":{"owner":"ses_owner","handle":"task-a"}}}]}' > "$FAKE_OPENCODE_SESSIONS"
            : > "$FAKE_WORKMUX_LOG"
            : > "$FAKE_OPENCODE_LOG"
            : > "$FAKE_OPENCODE_PROMPT_PAYLOAD"
            "$wrapper" send task-a "hello worker"
            grep -q '^workmux: path task-a$' "$FAKE_WORKMUX_LOG" ||
              fail 'plain send did not resolve the worktree path'
            if grep -q '^workmux: send ' "$FAKE_WORKMUX_LOG"; then
              fail 'plain send fell through despite a matching worker session'
            fi
            jq -e '.text == "hello worker" and .delivery == "queue"' \
              "$FAKE_OPENCODE_PROMPT_PAYLOAD" >/dev/null || fail 'plain send prompt payload mismatch'
            grep -q '^call: api post /api/session/ses_worker1/prompt -d ' "$FAKE_OPENCODE_LOG" ||
              fail 'plain send did not queue on the worker session'

            : > "$FAKE_WORKMUX_LOG"
            : > "$FAKE_OPENCODE_LOG"
            "$wrapper" send task-a "hello worker" --wait
            grep -q '^workmux: send task-a hello worker --wait$' "$FAKE_WORKMUX_LOG" ||
              fail 'send with options did not pass through unchanged'
            test ! -s "$FAKE_OPENCODE_LOG" || fail 'send with options queried the worker session'

            printf '%s\n' '{"data":[]}' > "$FAKE_OPENCODE_SESSIONS"
            : > "$FAKE_WORKMUX_LOG"
            : > "$FAKE_OPENCODE_LOG"
            "$wrapper" send task-a "hello worker"
            grep -q '^workmux: send task-a hello worker$' "$FAKE_WORKMUX_LOG" ||
              fail 'send without a matching session did not pass through'
            if grep -q '/prompt' "$FAKE_OPENCODE_LOG"; then
              fail 'send without a matching session queued a prompt'
            fi

            : > "$FAKE_WORKMUX_LOG"
            "$wrapper" add other --base main@origin --background >/dev/null
            grep -q '^workmux: add other --base main@origin --background$' "$FAKE_WORKMUX_LOG" ||
              fail 'non-spawn command did not pass through unchanged'

            : > "$FAKE_WORKMUX_LOG"
            if env -u REX_BLOCK OPENCODE_SESSION_ID=ses_owner XDG_STATE_HOME="$TMPDIR/state-empty" "$wrapper" list 2>"$TMPDIR/no-claim.err"; then
              fail 'wrapper accepted a missing Rex claim'
            fi
            grep -q 'no live Rex claim' "$TMPDIR/no-claim.err" ||
              fail 'wrapper did not explain the missing Rex claim'
            test ! -s "$FAKE_WORKMUX_LOG" || fail 'wrapper reached patched workmux without a claim'
            touch $out
          '';

        # wmseat-policy pre-remove stays fail-closed across handle, recorded
        # workmux PR head metadata and @ bookmark candidates with a fake gh.
        wmseat-policy = let
          fakeGh = pkgs.callPackage ../pkgs/seat-lifecycle-check/fake-gh.nix {};
        in
          pkgs.callPackage ../pkgs/wmseat-policy/check.nix {
            wmseatPolicy = pkgs.callPackage ../pkgs/wmseat-policy {gh = fakeGh;};
          };

        # The workmux seat lifecycle keeps the active handle bookmark across
        # jj-tidy, restores it on jjpush, records the PR head metadata and lets
        # the fail-closed policy verify the merged PR after bookmark cleanup.
        workmux-seat-lifecycle = let
          fakeGh = pkgs.callPackage ../pkgs/seat-lifecycle-check/fake-gh.nix {};
          jj-slug = pkgs.callPackage ../pkgs/jj-slug {};
        in
          pkgs.callPackage ../pkgs/seat-lifecycle-check {
            wmseatPolicy = pkgs.callPackage ../pkgs/wmseat-policy {gh = fakeGh;};
            jjpush = pkgs.callPackage ../pkgs/jj-tools/jjpush.nix {
              inherit jj-slug;
              gh = fakeGh;
            };
            jjTidy = pkgs.callPackage ../pkgs/jj-tools/jj-tidy.nix {};
          };

        # The plan gate is the human approval handoff; assert the headless
        # approve/dismiss/bad-flag contract without a live Rex block.
        plannotator-gate = pkgs.callPackage ../pkgs/plannotator-tui/tests/gate.nix {
          plannotator-tui = self.packages.${system}.plannotator-tui;
        };

        # The review workflow check asserts the Rex config keeps its generic
        # bindings and plannotator's Annotate wiring, that /review passes its
        # revset with -r instead of letting jj read it as a fileset, and that
        # the vendored Annotate module keeps its block-target normalization.
        review-workflow = pkgs.callPackage ../pkgs/review-workflow-check {
          rexConfig = ../modules/home/tui/ai-assistants/rex/init.lua;
          rexModule = ../modules/home/tui/ai-assistants/rex/default.nix;
          reviewCommand = ../modules/home/tui/ai-assistants/opencode/commands/review.md;
          orchestratorPrompt = ../modules/home/tui/ai-assistants/opencode/agents/orchestrator.md;
          annotateModule = pkgs.callPackage ../pkgs/plannotator-tui/annotate.nix {
            plannotator-tui = self.packages.${system}.plannotator-tui;
          };
        };

        # Rex 1.0.2-preview.2's session.new_layer with shell = none mangles the
        # symlinked single-binary coreutils /usr/bin/env argv0 ("-env"); every
        # deployed host must get the shebang wrapper that execs coreutils env
        # with the original arguments.
        rex-usrbinenv = let
          hosts = [
            "desktop"
            "hp-probook-wsl"
            "m920q"
            "surface"
          ];
          envShim = inputs.self.nixosConfigurations.desktop.config.environment.usrbinenv;
        in
          assert builtins.all (
            host: inputs.self.nixosConfigurations.${host}.config.environment.usrbinenv == envShim
          )
          hosts;
            pkgs.runCommand "rex-usrbinenv-check" {
              nativeBuildInputs = [pkgs.gnugrep];
            } ''
              grep -q '^#!' ${envShim}
              grep -Eq '^exec .*/bin/env "\$@"$' ${envShim}
              probe=$(${envShim} REX_ENV_PROBE=ok ${pkgs.bash}/bin/bash -c 'printf %s "$REX_ENV_PROBE"')
              test "$probe" = ok
              touch $out
            '';

        # The review TUI is the human handoff; a scratch git repo exercises
        # session creation, list, orchestrator note and read-back headlessly.
        # Test the pinned binary the tui module installs, not nixpkgs' 0.30.0.
        tuicr-review = pkgs.callPackage ../pkgs/tuicr-review-test {
          tuicr = self.packages.${system}.tuicr;
        };

        # The daemon's Prometheus vocabulary is a contract with the homepage
        # cards, the health dashboard and the alert rules; an upstream rename
        # silently empties those surfaces otherwise. The daemon source is the
        # single emitter (the textfile export copies its /metrics response), so
        # every metric name the consumers query must appear there. Builds under
        # `nix flake check`/CI; the eval-only namaka step does not run it.
        vitals-consumer-contract = pkgs.runCommand "vitals-consumer-contract" {} ''
          consumers=$(${pkgs.gnugrep}/bin/grep -ohE 'vitals_[a-z_]+' \
            ${../modules/system/homelab/homepage.nix} \
            ${../modules/system/homelab/config-health-dashboard.json} \
            ${../modules/system/homelab/monitoring.nix} | ${pkgs.coreutils}/bin/sort -u)
          emitted=$(${pkgs.gnugrep}/bin/grep -ohE 'vitals_[a-z_]+' \
            ${inputs.vitals.outPath}/daemon/src/bin/daemon.rs | ${pkgs.coreutils}/bin/sort -u)
          missing=$(${pkgs.coreutils}/bin/comm -23 \
            <(printf '%s\n' "$consumers") <(printf '%s\n' "$emitted"))
          if [ -n "$missing" ]; then
            echo "ERROR: consumers query vitals metrics the pinned daemon does not emit:" >&2
            printf '%s\n' "$missing" >&2
            exit 1
          fi
          touch $out
        '';

        # The assertions in modules/system/homelab/monitoring.nix cover
        # dashboard structure (UIDs, element references, datasource UIDs) but
        # not query text, so a typo'd PromQL expression renders an empty panel
        # without failing the deploy. gcx parses PromQL and panel units
        # offline. The description and editability rules stay off because they
        # flag 97 style findings across these six dashboards and gate nothing.
        grafana-dashboard-lint =
          pkgs.runCommand "grafana-dashboard-lint" {
            nativeBuildInputs = [pkgs.gcx];
          } ''
            export HOME=$TMPDIR
            gcx dev lint run --disable panel-title-description --disable uneditable-dashboard -o compact \
              ${../modules/system/homelab/config-health-dashboard.json} \
              ${../modules/system/homelab/drives-dashboard.json} \
              ${../modules/system/homelab/fritz-dashboard.json} \
              ${../modules/system/homelab/garmin-dashboard.json} \
              ${../modules/system/homelab/logs-dashboard.json} \
              ${../modules/system/homelab/power-dashboard.json}
            touch $out
          '';

        # Unit test for the comin post-deploy downgrade detector; also runs as
        # a prek hook on changes to tools/scripts/detect-downgrades.sh, its
        # shared predicate, or the test itself.
        detect-downgrades = pkgs.runCommand "detect-downgrades-unit-test" {} ''
          mkdir scripts
          cp ${../tools/scripts/detect-downgrades.sh} scripts/detect-downgrades.sh
          cp ${../tools/scripts/lib-downgrade-compare.sh} scripts/lib-downgrade-compare.sh
          cp ${../tools/scripts/test-detect-downgrades.sh} scripts/test-detect-downgrades.sh
          chmod +x scripts/*.sh
          ${pkgs.bash}/bin/bash scripts/test-detect-downgrades.sh
          touch $out
        '';

        # The kiosk profile lives on the persistence dataset, where Home
        # Manager's seed entries are read-only: the extensions directory is
        # 0555 with 0444 files and the rest are symlinks into the store. The
        # seed therefore only fills gaps. An earlier revision reinstalled every
        # file, which replaced the links with regular files (the next
        # activation moved them aside as .backup) and then failed to remove the
        # extension tree, leaving the browser unit in a restart loop.
        media-kiosk-profile-seed = let
          fixture = pkgs.runCommand "media-kiosk-profile-seed-fixture" {} ''
            mkdir -p $out/extensions
            printf 'user_pref("kiosk.fixture", true);\n' > $out/user.js
            printf 'fixture extension\n' > $out/extensions/uBlock0@raymondhill.net.xpi
            : > $out/.keep
          '';
          seed = pkgs.callPackage ../modules/home/gui/media-kiosk-seed.nix {
            userJs = "${fixture}/user.js";
            extensions = "${fixture}/extensions";
          };
        in
          pkgs.runCommand "media-kiosk-profile-seed-test" {} ''
            seed=${seed}/bin/media-kiosk-profile-seed

            # 1. A profile Home Manager already seeded: symlinks plus the
            #    read-only extensions directory, exactly as activation leaves
            #    it. The seed must change nothing and succeed.
            seeded=$TMPDIR/seeded
            profile=$seeded/.config/zen/kiosk
            mkdir -p "$profile/chrome" "$profile/extensions"
            ln -s ${fixture}/user.js "$profile/user.js"
            ln -s ${fixture}/.keep "$profile/.keep"
            ln -s ${fixture}/extensions/uBlock0@raymondhill.net.xpi "$profile/extensions/uBlock0@raymondhill.net.xpi"
            chmod 0555 "$profile/extensions"
            HOME=$seeded $seed
            test -L "$profile/user.js"
            test -L "$profile/.keep"
            test "$(stat -c %a "$profile/extensions")" = 555

            # 2. A profile the persistence mount emptied: the seed populates it
            #    from the store paths and exits 0. Chrome CSS is seeded by the
            #    Zenppuccin seed instead.
            fresh=$TMPDIR/fresh
            profile=$fresh/.config/zen/kiosk
            mkdir -p "$profile"
            HOME=$fresh $seed
            cmp ${fixture}/user.js "$profile/user.js"
            test ! -e "$profile/chrome/userChrome.css"
            cmp ${fixture}/extensions/uBlock0@raymondhill.net.xpi "$profile/extensions/uBlock0@raymondhill.net.xpi"
            test -e "$profile/.keep"

            # 3. A later start leaves existing entries alone, including one an
            #    older activation or the browser left as a regular file.
            rm "$profile/user.js"
            printf 'user_pref("kiosk.local", true);\n' > "$profile/user.js"
            HOME=$fresh $seed
            grep -q kiosk.local "$profile/user.js"
            test -L "$profile/extensions/uBlock0@raymondhill.net.xpi"

            touch $out
          '';

        # The Zenppuccin theme files must be real copies in each profile:
        # about: pages run sandboxed and cannot follow store symlinks. The seed
        # replaces Home Manager links, prunes stale theme files and leaves
        # identical files untouched so reruns are a no-op.
        zenppuccin-profile-seed = let
          inherit (inputs.nixpkgs) lib;
          zenppuccin = import ../lib/zenppuccin.nix;
          userChrome = pkgs.writeText "zenppuccin-test-userChrome.css" ''
            ${zenppuccin.imports.userChrome}

            #navigator-toolbox { display: none; }
          '';
          userContent = pkgs.writeText "zenppuccin-test-userContent.css" ''
            ${zenppuccin.imports.userContent}
          '';
          seed = pkgs.callPackage ../modules/home/gui/browsers/zenppuccin-seed.nix {
            profile = ".config/zen/default";
            theme = inputs.zenppuccin;
            inherit (zenppuccin) cssFiles;
            inherit userChrome userContent;
          };
        in
          pkgs.runCommand "zenppuccin-profile-seed-test" {} ''
            set -euo pipefail
            seed=${seed}/bin/zenppuccin-profile-seed
            userChrome=${userChrome}
            userContent=${userContent}

            # 1. Empty profile: real non-symlink files with the generated top
            #    level CSS and every pinned theme file.
            home=$TMPDIR/home
            profile=$home/.config/zen/default
            HOME=$home $seed
            test -f "$profile/chrome/userChrome.css"
            test ! -L "$profile/chrome/userChrome.css"
            cmp "$userChrome" "$profile/chrome/userChrome.css"
            test -f "$profile/chrome/userContent.css"
            test ! -L "$profile/chrome/userContent.css"
            cmp "$userContent" "$profile/chrome/userContent.css"
            ${lib.concatMapStrings (rel: ''
                f="$profile/chrome/zenppuccin/${rel}"
                test -f "$f"
                test ! -L "$f"
                cmp ${inputs.zenppuccin + "/${rel}"} "$f"
              '')
              zenppuccin.cssFiles}

            # 2. A rerun is a no-op: inodes and contents stay unchanged.
            before=$(find "$profile" -type f -printf '%P %i\n' | sort)
            HOME=$home $seed
            after=$(find "$profile" -type f -printf '%P %i\n' | sort)
            test "$before" = "$after"

            # 3. Home Manager symlinks are replaced by real copies and stale
            #    theme files are pruned.
            home2=$TMPDIR/home2
            profile=$home2/.config/zen/default
            mkdir -p "$profile/chrome/zenppuccin"
            ln -s "$userChrome" "$profile/chrome/userChrome.css"
            ln -s "$userContent" "$profile/chrome/userContent.css"
            printf 'stale\n' > "$profile/chrome/zenppuccin/stale.css"
            HOME=$home2 $seed
            test ! -L "$profile/chrome/userChrome.css"
            cmp "$userChrome" "$profile/chrome/userChrome.css"
            test ! -L "$profile/chrome/userContent.css"
            cmp "$userContent" "$profile/chrome/userContent.css"
            test ! -e "$profile/chrome/zenppuccin/stale.css"

            touch $out
          '';

        # The Windows deploy helper discovers profiles only from profiles.ini
        # (honouring IsRelative and skipping missing directories), writes real
        # copies over symlinks, preserves custom CSS and user.js lines around
        # its managed import/block, never touches prefs.js or unlisted
        # profiles, warns without removing a Sine-installed copy, and changes
        # nothing on a rerun.
        zenppuccin-windows-deploy =
          pkgs.runCommand "zenppuccin-windows-deploy-test" {
            nativeBuildInputs = [pkgs.python3];
          } ''
            set -euo pipefail
            stage=$TMPDIR/stage
            mkdir -p "$stage/theme/theme"
            printf '/* chrome */\n' > "$stage/theme/userChrome.css"
            printf '/* content */\n' > "$stage/theme/userContent.css"
            printf '/* mocha */\n' > "$stage/theme/theme/mocha.css"
            printf '/* tokens */\n' > "$stage/theme/theme/tokens.css"
            printf '@import "zenppuccin/userChrome.css";\n' > "$stage/userChrome.import"
            printf '@import "zenppuccin/userContent.css";\n' > "$stage/userContent.import"
            printf 'user_pref("toolkit.legacyUserProfileCustomizations.stylesheets", true);\nuser_pref("zenppuccin.accent", "mauve");\n' > "$stage/user.prefs.js"

            zen=$TMPDIR/zen
            rel=$zen/Profiles/abc.default
            back=$zen/Profiles/def.default
            absolute=$TMPDIR/absolute-profile
            unlisted=$zen/Profiles/unlisted
            mkdir -p "$rel/chrome/zenppuccin" "$rel/chrome/sine-mods/zenppuccin" "$back/chrome" "$absolute" "$unlisted"
            printf 'user_pref("keep", true);\n' > "$rel/user.js"
            printf 'user_pref("prefs.marker", true);\n' > "$rel/prefs.js"
            printf 'stale\n' > "$rel/chrome/zenppuccin/stale.css"
            printf '/* custom */\nbody { color: red; }\n' > "$rel/chrome/userChrome.css"
            printf 'body { color: blue; }\n' > "$rel/chrome/custom-target.css"
            ln -s "$rel/chrome/custom-target.css" "$rel/chrome/userContent.css"
            printf 'user_pref("keep", true);\n// BEGIN zenppuccin managed block (NixOS)\nuser_pref("old", 1);\n// END zenppuccin managed block (NixOS)\n' > "$back/user.js"
            printf '/* old */\n' > "$back/chrome/userChrome.css"
            printf 'user_pref("unlisted", true);\n' > "$unlisted/prefs.js"
            cat > "$zen/profiles.ini" <<EOF
            [Profile0]
            Name=Default
            IsRelative=1
            Path=Profiles/abc.default
            Default=1

            [Profile1]
            Name=Backslash
            IsRelative=1
            Path=Profiles\\def.default

            [Profile2]
            Name=Absolute
            IsRelative=0
            Path=$absolute

            [Profile3]
            Name=Missing
            IsRelative=1
            Path=Profiles/missing
            EOF
            python3 ${../modules/home/tui/zenppuccin-windows-deploy.py} "$stage" "$zen" 2>"$TMPDIR/err"

            grep -q 'sine-mods/zenppuccin already exists' "$TMPDIR/err"
            test -d "$rel/chrome/sine-mods/zenppuccin"
            test ! -e "$rel/chrome/zenppuccin/stale.css"
            test -f "$rel/chrome/zenppuccin/theme/mocha.css"
            test ! -L "$rel/chrome/zenppuccin/userChrome.css"
            test ! -L "$rel/chrome/userChrome.css"
            grep -q '^@import "zenppuccin/userChrome.css";$' "$rel/chrome/userChrome.css"
            grep -q 'body { color: red; }' "$rel/chrome/userChrome.css"
            test ! -L "$rel/chrome/userContent.css"
            grep -q '^@import "zenppuccin/userContent.css";$' "$rel/chrome/userContent.css"
            grep -q 'body { color: blue; }' "$rel/chrome/userContent.css"
            grep -q 'user_pref("keep", true);' "$rel/user.js"
            grep -q 'user_pref("zenppuccin.accent", "mauve");' "$rel/user.js"
            test "$(grep -c 'BEGIN zenppuccin' "$rel/user.js")" -eq 1
            cmp "$rel/prefs.js" <(printf 'user_pref("prefs.marker", true);\n')
            test ! -e "$unlisted/chrome"
            test ! -e "$zen/Profiles/missing"
            test -f "$absolute/chrome/zenppuccin/theme/tokens.css"
            test -f "$back/chrome/zenppuccin/theme/mocha.css"
            grep -q '^@import "zenppuccin/userChrome.css";$' "$back/chrome/userChrome.css"
            grep -q '/\* old \*/' "$back/chrome/userChrome.css"
            grep -q 'user_pref("keep", true);' "$back/user.js"
            ! grep -q 'user_pref("old", 1);' "$back/user.js"
            test "$(grep -c 'BEGIN zenppuccin' "$back/user.js")" -eq 1

            before=$(find "$zen" "$absolute" -type f -printf '%p %i\n' | sort)
            python3 ${../modules/home/tui/zenppuccin-windows-deploy.py} "$stage" "$zen" 2>/dev/null
            after=$(find "$zen" "$absolute" -type f -printf '%p %i\n' | sort)
            test "$before" = "$after"
            test "$(grep -c 'zenppuccin managed import' "$rel/chrome/userChrome.css")" -eq 1
            test "$(grep -c 'zenppuccin managed import' "$rel/chrome/userContent.css")" -eq 1

            touch $out
          '';

        cosmic-system = pkgs.runCommand "cosmic-system-eval" {} ''
          test -n "${builtins.unsafeDiscardStringContext cosmicEval.config.system.build.toplevel.drvPath}"
          test -n "${builtins.unsafeDiscardStringContext cosmicEval.config.home-manager.users.${inputs.self.lib.user}.home.activationPackage.drvPath}"
          test -n "${pkgs.lib.optionalString cosmicEval.config.home-manager.users.${inputs.self.lib.user}.wayland.desktopManager.cosmic.enable "cosmic-home-evaluated"}"
          test -x ${pkgs.callPackage ../pkgs/cosmic-ext-applet-clipboard-manager {}}/bin/cosmic-ext-applet-clipboard-manager
          touch $out
        '';

        # hp-probook-vmware is an opt-in shelf configuration, and wayle is
        # reachable only from it. No other job evaluates the shelf, so a stale
        # module would surface on the VM's next boot; evaluate the toplevel
        # here.
        legacy-vmware-eval = pkgs.runCommand "legacy-vmware-eval" {} ''
          test -n "${builtins.unsafeDiscardStringContext self.legacyConfigurations.hp-probook-vmware.config.system.build.toplevel.drvPath}"
          touch $out
        '';
      };

    devShells.default = pkgs.mkShell {
      packages = with pkgs;
        [
          actionlint # GitHub Actions linter for pre-commit hooks
          alejandra
          bashInteractive
          deadnix
          fish
          flake-checker # Flake input health monitoring
          gcx # Offline Grafana dashboard linter (grafana-dashboard-lint)
          git
          inotify-tools # File system watching for niri-watch
          jq # JSON processing for profiling and build scripts
          just # Task runner for development workflows
          kdlfmt # Validates zellij layouts in the prek hook
          markdownlint-cli # Markdown linter used by the treefmt markdownlint formatter
          nix-update # Bump versions/hashes of pinned packages in pkgs/
          prettier
          shellcheck # Shell script linting for pre-commit hooks
          pre-commit-hook-ensure-sops
          ssh-to-age
          statix
          taplo
          treefmt
          yamlfmt # YAML formatting for the pre-commit hook
          inputs.namaka.packages.${pkgs.stdenv.hostPlatform.system}.default # Snapshot testing
          ripgrep # forbid-corporate-strings.sh fails closed without it
          # The one heavy slot per host: the worker brief's heavy checks run as
          # `heavy <command>` so a concurrent `nix flake check` waits instead of
          # oversubscribing the host.
          self.packages.${system}.heavy
        ]
        ++ [prekJj];

      name = "nixos-config";

      # No hook installation here: jj never runs Git hooks, and hooks run via
      # prek, jjpush and CI instead. A colocated workspace shares the primary
      # checkout's hooks directory, so installing from one would rewrite the
      # primary's shims on every shell.
    };

    formatter = pkgs.treefmt;
  };
}
