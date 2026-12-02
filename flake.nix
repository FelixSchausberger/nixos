{
  description = "NixOS and Home-Manager flake";

  # Nix reads nixConfig before full evaluation, so these values must stay
  # literals: the shared list in lib/caches.nix cannot be imported here. The
  # system module (modules/system/nix.nix) writes that file into nix.settings,
  # and CI keeps its own copy in .github/actions/nix-setup/action.yml. Keep
  # all three in step; the module copy is the one builds on a host use.
  nixConfig = {
    extra-substituters = [
      "https://cache.nixos.org?priority=1"
      "https://nix-community.cachix.org?priority=5"
      "https://felixschausberger.cachix.org?priority=7"
      "https://walker.cachix.org?priority=13"
      "https://walker-git.cachix.org?priority=14"
      "https://yazi.cachix.org?priority=20"
      "https://claude-code.cachix.org?priority=21"
      "https://niri-epireyn.cachix.org?priority=22"
      "https://noctalia.cachix.org?priority=23"
      "https://pre-commit-hooks.cachix.org?priority=24"
      "https://nixpkgs-unfree.cachix.org?priority=30"
      "https://install.determinate.systems?priority=35"
    ];
    extra-trusted-public-keys = [
      "cache.nixos.org-1:6NCHdD59X431o0gWypbMrAURkbJ16ZPMQFGspcDShjY="
      "nix-community.cachix.org-1:mB9FSh9qf2dCimDSUo8Zy7bkq5CX+/rkCWyvRCYg3Fs="
      "felixschausberger.cachix.org-1:vCZvKWZ13V7CxC7HjRPqZJTwcKLJaaxYnfQsUIkDFaE="
      "walker.cachix.org-1:fG8q+uAaMqhsMxWjwvk0IMb4mFPFLqHjuvfwQxE4oJM="
      "walker-git.cachix.org-1:vmC0ocfPWh0S/vRAQGtChuiZBTAe4wiKDeyyXM0/7pM="
      "yazi.cachix.org-1:Dcdz63NZKfvUCbDGngQDAZq6kOroIrFoyO064uvLh8k="
      "yazi.cachix.org-1:ot2ynJHj5l8T+FaRjblM6YV3sLzuEEr/KK10lC3aIaA="
      "claude-code.cachix.org-1:YeXf2aNu7UTX8Vwrze0za1WEDS+4DuI2kVeWEE4fsRk="
      "niri-epireyn.cachix.org-1:tlVyFN7CtsDT+ZcLPS+ekFWeT1X6X4OqvWqbBMyIzFA="
      "noctalia.cachix.org-1:pCOR47nnMEo5thcxNDtzWpOxNFQsBRglJzxWPp3dkU4="
      "pre-commit-hooks.cachix.org-1:Pkk3Panw5AW24TOv6kz3PvLhlH8puAsJTBbOPmBo7Rc="
      "nixpkgs-unfree.cachix.org-1:hqvoInulhbV4nJ9yJOEr+4wxhDV4xq2d1DK7S6Nqlt4="
    ];
    # Cache robustness settings
    narinfo-cache-positive-ttl = 3600; # 1 hour for R2 presigned URLs
    connect-timeout = 5; # Fast fail on connection issues
    stalled-download-timeout = 30; # Detect stalled downloads quickly

    # Determinate Nix-specific settings (ignored by standard Nix)
    # lazy-trees enables faster evaluation by only copying necessary files
    lazy-trees = true;
  };

  inputs = {
    # === CORE INPUTS (Used by all hosts) ===
    # Core Nix infrastructure (always needed)

    # Nixpkgs source: the nixos-unstable *channel* tarball, not the GitHub
    # branch of the same name. The channel publishes a revision only after
    # Hydra completes an eval cycle for it, so cache.nixos.org is populated
    # for the locked revision; the branch tip can race ahead of the cache
    # and the daily-updates cache-coverage gate would then refuse to open
    # the lock PR. Rolling FlakeHub "0.1" had the same problem and also
    # forced multi-hour source builds on every host.
    nixpkgs.url = "tarball+https://channels.nixos.org/nixos-unstable/nixexprs.tar.xz";
    # Shared rust-overlay and flake-utils; all inputs that use them follow these
    # to avoid fetching and evaluating duplicate copies during flake evaluation
    rust-overlay = {
      url = "github:oxalica/rust-overlay";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    flake-utils.url = "github:numtide/flake-utils";
    flake-parts.url = "github:hercules-ci/flake-parts";

    home-manager = {
      url = "github:nix-community/home-manager";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # System utilities (shared by TUI and GUI)
    # Determinate Nix modules (only used when useDeterminateNix = true)
    # See: https://github.com/DeterminateSystems/determinate?tab=readme-ov-file#installing-using-our-nix-flake
    # Concrete FlakeHub artifact URL: `nix flake update` never moves it, and
    # the `*` semver channel is avoided because it can resolve to a release
    # older than the deployed determinate-nix. Bump version and UUID
    # together, by hand.
    determinate.url = "https://api.flakehub.com/f/pinned/DeterminateSystems/determinate/3.24.2/01a1abec-122b-7762-9bf3-b517e8361a53/source.tar.gz";
    disko = {
      url = "github:nix-community/disko";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    impermanence = {
      url = "github:nix-community/impermanence";
      inputs.home-manager.follows = "home-manager";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # Pull-based GitOps deployment: hosts poll the public GitHub main branch
    # and deploy nixosConfigurations.<hostname> automatically
    comin = {
      url = "github:nlewo/comin";
      inputs.nixpkgs.follows = "nixpkgs";
      # comin's treefmt-nix defaults to pinning its own nixpkgs-unstable
      # branch, which dragged a second, frozen nixpkgs into flake.lock (the
      # stale Feb 2026 node). Follow the root nixpkgs so the lock carries
      # exactly one nixpkgs.
      inputs.treefmt-nix.inputs.nixpkgs.follows = "nixpkgs";
    };
    nixos-hardware = {
      url = "github:NixOS/nixos-hardware";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    nix-index-database = {
      url = "github:nix-community/nix-index-database";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    nur = {
      url = "github:nix-community/NUR";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    nixos-wsl = {
      url = "github:nix-community/NixOS-WSL";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    sops-nix = {
      url = "github:Mic92/sops-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    namaka = {
      url = "github:nix-community/namaka";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # Nix package manager on Android (a Termux fork; proot-based, no root).
    # Consumed only by the nixOnDroidConfigurations flake output (flake-parts/
    # droid.nix, module tree in droid/): it declares the phone's terminal
    # environment without touching any NixOS host. nixpkgs and home-manager
    # follow the fleet pins so the phone shares the same package set instead
    # of fetching a second nixpkgs. Install the com.termux.nix app (F-Droid),
    # then `nix-on-droid switch --flake .#phone`.
    nix-on-droid = {
      url = "github:nix-community/nix-on-droid";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.home-manager.follows = "home-manager";
    };

    # Editors (used by both TUI and GUI hosts)
    nixvim = {
      url = "github:nix-community/nixvim";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # Neovim master (0.13 nightly) for programs.nixvim. The overlay ships
    # the raw unwrapped drv nixvim's package option expects, built against
    # the overlay's own fresh nixpkgs - deliberately NOT following the
    # fleet pin, since master needs newer lua/treesitter than a channel
    # narrow enough for the rest of the fleet provides.
    #
    # Pinned, not daily: the overlay tracks master and upstream ships no CI
    # of its own, so nothing pre-builds its closure - a blanket bump would
    # have every host candidate recompile neovim from source every day.
    # The daily updater skips this input (daily-updates.yml); bumps here
    # are deliberate. The first bump compiles master once on the runner
    # and the personal cache then serves it to every host.
    neovim-nightly-overlay = {
      url = "github:nix-community/neovim-nightly-overlay";
    };
    # Declarative Helix config with Steel plugin support
    nhx = {
      url = "github:Ra77a3l3-jar/nhx";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # TTT (Terminal Text Tool): the terminal IDE herdr opens as its editor
    # pane. Upstream ships no tagged release with a pinned flake, so the lock
    # pins the branch head; bump deliberately. The companion plugin repos are
    # consumed as plain sources (flake = false) and copied into TTT's plugin
    # directory by modules/home/tui/ttt.
    ttt = {
      url = "github:eugenioenko/ttt";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.flake-utils.follows = "flake-utils";
    };
    ttt-plugins = {
      url = "github:eugenioenko/ttt-plugins";
      flake = false;
    };
    ttt-vim = {
      url = "github:eugenioenko/ttt-vim";
      flake = false;
    };

    # File manager (used by both TUI and GUI). The package comes from
    # nixpkgs because the Home Manager yazi module overrides it with
    # extraPackages, a shape the upstream flake package does not accept.

    # AI assistants (hourly updates)
    claude-code-nix = {
      url = "github:sadjow/claude-code-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # OpenCode, pinned to a tag for reproducibility. The flake builds
    # packages/cli as the `opencode2` binary; the fleet ships one harness, so
    # nothing here depends on a V1 build being present.
    #
    # Tag, not a floating rev: only the v2 lineage ships the `packages/cli`
    # build the launcher depends on (the `2.0` branch is a stale exploration
    # snapshot without the opencode2 symlink). Bumps stay tag-only.
    #
    # v2.0.23 repaired the packaging defects that needed an overrideAttrs in
    # the v2 module until then: nix/opencode.nix now generates shell
    # completions with `--completions <shell>` instead of the `completion`
    # subcommand upstream removed, whose empty output aborted installPhase.
    #
    # nix/opencode.nix records a fixed-output hash for a node_modules tree
    # produced by `bun install` (nix/hashes.json). That output tracks the bun
    # version, so the build must not inherit the floating `nixpkgs` input: a
    # nixpkgs bump carrying a new bun changes node_modules/.bun and fails with
    # a fixed-output hash mismatch, stalling the daily lock refresh. Use a
    # rev-pinned nixpkgs, which the daily update cannot move. The pin is the
    # v2.4.3 tag's own nixpkgs rev, so its bun and node_modules hash match the
    # tagged release. The earlier v2.3.0 tag pinned bun 1.4.2, whose compiler
    # resolves the `ws` re-export to the runtime's built-in and crashes the
    # binary at startup, which is why the rev pin predates this bump.
    nixpkgs-opencode2 = {
      url = "github:NixOS/nixpkgs/e21fec321d73511849707a7585e4ea155ee4bf40";
    };
    opencode-v2 = {
      url = "github:anomalyco/opencode/v2.4.3";
      inputs.nixpkgs.follows = "nixpkgs-opencode2";
    };

    # Yazi plugins
    yazi-clipboard = {
      url = "github:DreamMaoMao/clipboard.yazi";
      flake = false;
    };
    yazi-eza-preview = {
      url = "github:ahkohd/eza-preview.yazi";
      flake = false;
    };
    yazi-mount = {
      url = "github:SL-RU/mount.yazi";
      flake = false;
    };
    yazi-starship = {
      url = "github:Rolv-Apneseth/starship.yazi";
      flake = false;
    };
    yazi-plugins = {
      url = "github:yazi-rs/plugins";
      flake = false;
    };

    # Installation tools (useful for portable/recovery)
    nixos-wizard = {
      url = "github:km-clay/nixos-wizard";
      inputs.nixpkgs.follows = "nixpkgs";
      # The wizard's disko otherwise pins its own nixpkgs (a 2025-05 copy in
      # the lock); follow the root input.
      inputs.disko.inputs.nixpkgs.follows = "nixpkgs";
      # Same for fenix: its own nixpkgs was frozen at 2025-07 in the lock and
      # dragged a second, year-stale nixpkgs into every evaluation.
      inputs.fenix.inputs.nixpkgs.follows = "nixpkgs";
    };

    # === GUI-SPECIFIC INPUTS (Only used by GUI hosts) ===
    # Desktop environment managers
    cosmic-manager = {
      url = "github:HeitorAugustoLN/cosmic-manager";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.home-manager.follows = "home-manager";
    };

    # Desktop environments
    niri = {
      url = "github:epireyn/niri-flake";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Window manager and system tools
    ironbar = {
      url = "github:JakeStanger/ironbar";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    vitals = {
      url = "github:FelixSchausberger/vitals";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.rust-overlay.follows = "rust-overlay";
      # vitals' treefmt-nix pins its own nixpkgs; follow the root input.
      inputs.treefmt-nix.inputs.nixpkgs.follows = "nixpkgs";
    };
    # jj workspace manager for coding agents. The command, its board test and
    # the generic Home Manager module live in the project; this repo pins it
    # and keeps the fleet badge, digest, keybindings and gc unit.
    rookery = {
      url = "github:FelixSchausberger/rookery/v0.8.1";
      inputs.nixpkgs.follows = "nixpkgs";
      # rookery's treefmt-nix pins its own nixpkgs; follow the root input.
      inputs.treefmt-nix.inputs.nixpkgs.follows = "nixpkgs";
    };
    # Rex terminal multiplexer (prebuilt, proprietary). The pinned preview is
    # the server build embedded in Rex for Windows preview.46, so the m920q
    # server and the client share one API revision. The immutable release URL
    # keeps the daily lock refresh from moving the pair apart; bump it together
    # with the Windows client.
    rex = {
      url = "https://pkgs.superlogical.com/rex/nix/preview/0.1.0-preview.27.tar.gz";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    ala-lape = {
      url = "git+https://git.madhouse-project.org/algernon/ala-lape.git";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    walker = {
      url = "github:abenz1267/walker";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.elephant.follows = "elephant";
    };
    # Declared at the root rather than as walker's nested input: nix-on-droid's
    # bootstrap ships Nix 2.20, which treats a transitive follows through a
    # non-root input as an indirect 'flake:elephant' and then cannot resolve
    # the lock (walker/elephant fails with "cannot find flake 'flake:elephant'").
    elephant = {
      url = "github:abenz1267/elephant";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    wired = {
      url = "github:Toqozz/wired-notify";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.rust-overlay.follows = "rust-overlay";
    };
    # Noctalia shell (native C++ Wayland shell). Pinned to the cachix
    # branch so pre-built binaries hit the cache; deliberately WITHOUT
    # nixpkgs.follows, which would change the derivation hash and force
    # local rebuilds (see https://docs.noctalia.dev/noctalia/getting-started/nixos/).
    noctalia = {
      url = "github:noctalia-dev/noctalia/cachix";
    };
    # Dank Material Shell (QML/quickshell shell + Go daemon). The stable
    # branch carries the reviewed module output set; nixpkgs follows the
    # fleet channel so the HM module evaluates against the same pkgs set.
    # flake-compat and dank-qml-common come from the registry as transitive
    # inputs of the DMS flake itself. First build compiles the Go daemon
    # (~vendor-deps only; quickshell ships from the nixpkgs cache).
    dms = {
      url = "github:AvengeMedia/DankMaterialShell/stable";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # GUI Applications
    spicetify-nix = {
      url = "github:Gerg-L/spicetify-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    typix = {
      url = "github:loqusion/typix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    zen-browser = {
      url = "github:0xc000022070/zen-browser-flake";
      inputs.home-manager.follows = "home-manager";
    };

    # Shell autocomplete assistant (fish-like completions for bash)
    # Pinned to a release tag: the daily dependency update cannot move a tag,
    # so bumps are deliberate.
    iris = {
      url = "github:versenilvis/IRIS/v0.8.1";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Themes
    stylix = {
      url = "github:danth/stylix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs = inputs:
    inputs.flake-parts.lib.mkFlake {inherit inputs;} (
      {config, ...}: {
        systems = ["x86_64-linux"];

        imports = [
          ./home/profiles
          ./hosts
          ./flake-parts/apps.nix
          ./flake-parts/packages.nix
          ./flake-parts/dev.nix
          ./flake-parts/droid.nix
        ];

        flake = {
          # Utility functions
          lib = rec {
            # Centralized defaults - single source of truth
            caches = import ./lib/caches.nix;
            defaults = import ./lib/defaults.nix;
            fonts = import ./lib/fonts.nix;
            catppuccinColors = import ./modules/home/themes/catppuccin-colors.nix {
              inherit (inputs.nixpkgs) lib;
            };
            themeSchemes = import ./lib/themes.nix;
            hosts = import ./lib/hosts.nix;
            homelabPorts = import ./lib/homelab-ports.nix;
            sshKeys = import ./lib/ssh-keys.nix;
            wallpapers = import ./lib/wallpapers.nix;

            # Deployed fleet, as the key set of nixosConfigurations
            # (hosts/default.nix). CI warm-up matrices, the deploy recipes and
            # the cache push read this instead of keeping copies of the list:
            # promoting or retiring a host edits hosts/default.nix only.
            deployedHosts = builtins.attrNames config.flake.nixosConfigurations;

            inherit (defaults.system) user;
            inherit (defaults) personalInfo paths;
          };
        };
      }
    );
}
