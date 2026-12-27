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
        # rendered worker/orchestrator/design-auditor policies for the Rookery
        # workflow, not just the source text.
        opencode-permissions = let
          home = inputs.self.nixosConfigurations.desktop.config.home-manager.users.${inputs.self.lib.user};
        in
          pkgs.callPackage ../pkgs/opencode-permissions-check {
            worker = home.xdg.configFile."opencode/agents/worker.md".source;
            orchestrator = home.xdg.configFile."opencode/agents/orchestrator.md".source;
            designAuditor = home.xdg.configFile."opencode/agents/design-auditor.md".source;
            config = home.xdg.configFile."opencode/opencode.jsonc".source;
            cliConfig = home.xdg.configFile."opencode/cli.json".source;
          };

        # The Rookery module uses the existing shared workspace base with the
        # board and GC timer off, and the removed seat manager surface is gone
        # from the rendered home configuration.
        rookery-config = let
          home = inputs.self.nixosConfigurations.desktop.config.home-manager.users.${inputs.self.lib.user};
          lib = inputs.nixpkgs.lib;
          packageNames = map (pkg: pkg.name or "") home.home.packages;
          hasPackage = needle: builtins.any (name: lib.hasInfix needle name) packageNames;
        in
          assert inputs ? rookery;
          assert !(inputs ? workmux);
          assert home.programs.rookery.enable;
          assert home.programs.rookery.base == "${home.home.homeDirectory}/.local/share/ocws";
          assert !home.programs.rookery.tui.enable;
          assert !home.programs.rookery.gc.enable;
          assert hasPackage "rookery-configured";
          assert !(hasPackage "rookery-tui");
          assert !(hasPackage "workmux");
          assert !(hasPackage "opencode-native-worker");
          assert !(builtins.hasAttr "workmux/config.yaml" home.xdg.configFile);
          assert !(builtins.hasAttr "opencode/workmux-status" home.xdg.configFile);
            pkgs.runCommand "rookery-config-check" {} "touch $out";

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
