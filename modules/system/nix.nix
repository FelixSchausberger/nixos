{
  inputs,
  lib,
  pkgs,
  ...
}: {
  imports = [
    inputs.nix-index-database.nixosModules.nix-index
  ];

  # Determinate Nix configuration handled by nixosModules.default
  # Nixpkgs configuration
  nixpkgs = {
    config = {
      allowUnfree = true;
      allowBroken = true;
      # Keep aliases enabled - required for deprecated packages still using old names
      # Note: Some aliases like wrapGAppsHook have been converted to throw errors
      # and cannot be overridden via overlays due to evaluation order
    };
    overlays = [
      inputs.nur.overlays.default
      # comin's module defaults services.comin.package to pkgs.comin, which
      # nixpkgs does not ship; the package comes from the comin input.
      inputs.comin.overlays.default
      # Custom overlay for TUI-specific packages
      (final: prev: let
        zellijPlugins = prev.callPackage ../../pkgs/zellij-plugins {};
        zjstatus = prev.zellijPlugins.zjstatus;
      in {
        inherit zjstatus;
        inherit (zellijPlugins) zjhints;
        harpoon-plugin = zellijPlugins.harpoon;
        inherit (zellijPlugins) zellij-forgot;
        dssh = final.callPackage ../../pkgs/dssh {};
      })
    ];
  };

  nix = {
    settings = {
      # Basic settings
      experimental-features = [
        "nix-command"
        "flakes"
        "pipe-operators"
      ];
      accept-flake-config = true; # Trust flake nixConfig settings (safe for own configurations)
      auto-optimise-store = true;
      trusted-users = [
        "root"
        "@wheel"
      ];
      warn-dirty = false;

      # GitHub token authentication (using sops secret)
      # Note: This is set via extraOptions since it needs runtime secret path
      # access-tokens config is handled below in extraOptions

      # Network optimization for faster downloads
      max-substitution-jobs = 4; # Parallel downloads
      http-connections = 25; # More HTTP connections
      connect-timeout = 15; # Allow more time for slow caches
      stalled-download-timeout = 600; # 10 minutes for large/slow downloads

      # Build optimization
      # Limit parallelism to prevent "too many files open" during evaluation
      # High values exhaust file handles when evaluating multiple host configurations
      cores = lib.mkDefault 4; # Limit cores per build (was 0 = all)
      max-jobs = lib.mkDefault 4; # Limit parallel jobs (was "auto")
      keep-going = true; # Continue building other derivations on failure

      # Store optimization for better performance
      keep-outputs = lib.mkDefault true; # Keep build dependencies for faster rebuilds
      keep-derivations = lib.mkDefault true; # Keep derivations for faster evaluation

      # Disk space management
      min-free = 5368709120; # 5GB - trigger GC when less than 5GB free
      max-free = 10737418240; # 10GB - stop GC when 10GB free

      # Build performance improvements
      builders-use-substitutes = true; # Allow builders to use substitutes
      require-sigs = true; # Security: require signatures

      # Evaluation performance
      eval-cache = true; # Cache evaluation results

      # Substituters and keys: one list, shared with the flake's nixConfig
      # (lib/caches.nix). Both places used to keep their own copy and drifted.
      extra-substituters = inputs.self.lib.caches.substituters;
      extra-trusted-public-keys = inputs.self.lib.caches.publicKeys;
    };
  };

  # Disable default nix gc service (we use custom maintenance service)
  nix.gc.automatic = false;

  environment.systemPackages = [
    pkgs.git # Flakes need git
  ];

  programs.nix-index-database.comma.enable = true;
}
