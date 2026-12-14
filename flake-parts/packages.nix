{inputs, ...}: {
  perSystem = {pkgs, ...}: let
    zellijPlugins = pkgs.callPackage ../pkgs/zellij-plugins {};

    # Bookmark slug derivation used by jjpush.
    jj-slug = pkgs.callPackage ../pkgs/jj-slug {};

    # jj workspace workflow commands, split out of the home-manager module so
    # each tool is a reviewable derivation. jjpush depends on jj-slug.
    jjTools = pkgs.callPackage ../pkgs/jj-tools {inherit jj-slug;};

    makeISO = modules:
      (inputs.nixpkgs.lib.nixosSystem {
        inherit (pkgs.stdenv.hostPlatform) system;
        specialArgs = {
          inherit inputs;
          repoConfig = import ../config.nix;
        };
        inherit modules;
      }).config.system.build.isoImage;

    # AirPlay sender shared by the receiver harness and its VM test.
    doubletake = pkgs.callPackage ../pkgs/doubletake {};

    # Every tests-vm/default.nix entry becomes packages.test-<name>, making that
    # attrset the only registry a new test needs an entry in.
    vmTests = import ../tests-vm {
      inherit pkgs inputs;
      inherit (inputs) self;
    };
  in {
    # Expose nixpkgs for easier local builds (e.g., nix build .#fishPlugins.autopair)
    legacyPackages = pkgs;

    packages =
      {
        jj-lsp = pkgs.callPackage ../pkgs/jj-lsp {};

        # Markdown viewer/editor for Rex panes, loaded by the Rex config.
        rex-doc = pkgs.callPackage ../pkgs/rex-doc {};

        # Obsidian notes plugin loaded by the Rex config.
        rex-obsidian = pkgs.callPackage ../pkgs/rex-obsidian {};

        # Terminal Markdown and diff annotator used by the Rex plan gate.
        plannotator-tui = pkgs.callPackage ../pkgs/plannotator-tui {};

        # Code review TUI; pinned ahead of nixpkgs for the change-id comment fix.
        tuicr = pkgs.callPackage ../pkgs/tuicr {};

        # Instant AI Git Commit message generator (from nixpkgs)
        inherit (pkgs) lumen;

        # Moonlight-protocol client used as the m920q kiosk game library
        nightjar = pkgs.callPackage ../pkgs/nightjar {};

        # SSH connection manager
        dssh = pkgs.callPackage ../pkgs/dssh {};

        # AirPlay sender used by the receiver test harness and VM test
        inherit doubletake;

        # Local UxPlay + doubletake loop for receiver iteration without a Mac
        airplay-harness = pkgs.callPackage ../pkgs/airplay-harness {inherit doubletake;};

        # GrapheneOS provisioning for the Pixel 10a manifest in lib/phone.nix:
        # wraps adb/fdroidcl, renders Obtainium imports, prints the lanes
        # Android only offers interactively.
        pixel-provision = pkgs.callPackage ../pkgs/pixel-provision {};

        # Bookmark slug derivation used by jjpush
        inherit jj-slug;

        # jj workspace workflow commands (jj-tidy, jjwork, jjpush, jjtest, jjseat)
        inherit (jjTools) jj-tidy jjwork jjpush jjtest jjseat;

        # One heavy slot per host for the multi-GB validation commands
        heavy = pkgs.callPackage ../pkgs/heavy {};

        inherit
          (zellijPlugins)
          harpoon
          zellij-forgot
          zjhints
          ;

        # Prometheus exporter for AdGuard Home
        adguard-exporter = pkgs.callPackage ../pkgs/adguard-exporter {};

        # Nextcloud calendar to Grafana annotation syncer (garmin.nix)
        garmin-calendar-sync = pkgs.callPackage ../pkgs/garmin-calendar-sync {};

        # Homelab topology diagram generator (D2 → SVG + HTML)
        homelab-topology = pkgs.callPackage ../pkgs/topology {
          m920qConfig = inputs.self.nixosConfigurations.m920q.config;
        };

        # COSMIC clipboard applet; nixpkgs has no package and nixos-cosmic's
        # copy tracks a 2025 source, so build the active upstream here.
        cosmic-ext-applet-clipboard-manager = pkgs.callPackage ../pkgs/cosmic-ext-applet-clipboard-manager {};

        # Terminal CalDAV task manager (TUI) for the homelab PIM stack
        cfait = pkgs.callPackage ../pkgs/cfait {};

        # OpenCode -> OSC 7577 resume reporter for Rex server restarts
        opencode-osc7577 = pkgs.callPackage ../pkgs/opencode-osc7577 {};

        # Native OpenCode client (Rust TUI) trialled beside the TypeScript one
        opencode-native = pkgs.callPackage ../pkgs/opencode-native {};

        # Parallel agent worktree manager, exposed for smoke tests
        workmux = inputs.workmux.packages.${pkgs.stdenv.hostPlatform.system}.default;

        # Applications
        quantumlauncher = pkgs.callPackage ../pkgs/quantumlauncher {};

        # Vitals health monitoring (from local vitals repo)
        vitals-daemon = inputs.vitals.packages.${pkgs.stdenv.hostPlatform.system}.daemon;
        vitals-cli = inputs.vitals.packages.${pkgs.stdenv.hostPlatform.system}.cli;
        vitals-tui = inputs.vitals.packages.${pkgs.stdenv.hostPlatform.system}.tui;

        # Minimal installer ISO (fast rebuilds for testing)
        installer-iso-minimal = makeISO [../hosts/installer-minimal];

        # Full installer ISO (comprehensive recovery environment)
        installer-iso-full = makeISO [../hosts/installer];

        # Portable recovery ISO (TUI-only live USB with ZFS + recovery tooling)
        installer-iso-portable = makeISO [../hosts/portable];
      }
      // builtins.listToAttrs (map (name: {
        name = "test-${name}";
        value = vmTests.${name};
      }) (builtins.attrNames vmTests));
  };
}
