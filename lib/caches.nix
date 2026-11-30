# Substituters and their public keys, shared by the flake's nixConfig and the
# NixOS module that writes nix.settings. Two hand-maintained lists drifted
# apart: the module kept advertising caches for Hyprland, Helix and devenv
# after those tools left the tree, while the flake advertised the niri,
# Noctalia and pre-commit-hooks caches the daemon never learned about.
#
# A cache that serves none of the closure costs one fast 404 per path, so the
# list stays explicit rather than maximal: every entry here backs a package
# the tree actually builds.
#
# Priorities order the caches. cache.nixos.org stays first because Hydra's
# store is the superset; personal and project caches follow. The yazi cache
# carries two keys because Cachix re-keyed it: paths signed before the
# rotation verify only against the old key.
{
  substituters = [
    "https://cache.nixos.org?priority=1"
    "https://nix-community.cachix.org?priority=5"
    "https://felixschausberger.cachix.org?priority=7"

    # Project caches: walker (launcher), yazi (file manager), niri (compositor),
    # Noctalia (desktop shell), pre-commit-hooks (devshell).
    "https://walker.cachix.org?priority=13"
    "https://walker-git.cachix.org?priority=14"
    "https://yazi.cachix.org?priority=20"
    "https://niri-epireyn.cachix.org?priority=22"
    "https://noctalia.cachix.org?priority=23"
    "https://pre-commit-hooks.cachix.org?priority=24"

    # claude-code-nix and the unfree set.
    "https://claude-code.cachix.org?priority=21"
    "https://nixpkgs-unfree.cachix.org?priority=30"

    # Binaries for Determinate Nix itself.
    "https://install.determinate.systems?priority=35"
  ];

  publicKeys = [
    "cache.nixos.org-1:6NCHdD59X431o0gWypbMrAURkbJ16ZPMQFGspcDShjY="
    "nix-community.cachix.org-1:mB9FSh9qf2dCimDSUo8Zy7bkq5CX+/rkCWyvRCYg3Fs="
    "felixschausberger.cachix.org-1:vCZvKWZ13V7CxC7HjRPqZJTwcKLJaaxYnfQsUIkDFaE="

    "walker.cachix.org-1:fG8q+uAaMqhsMxWjwvk0IMb4mFPFLqHjuvfwQxE4oJM="
    "walker-git.cachix.org-1:vmC0ocfPWh0S/vRAQGtChuiZBTAe4wiKDeyyXM0/7pM="
    "yazi.cachix.org-1:Dcdz63NZKfvUCbDGngQDAZq6kOroIrFoyO064uvLh8k="
    "yazi.cachix.org-1:ot2ynJHj5l8T+FaRjblM6YV3sLzuEEr/KK10lC3aIaA="
    "niri-epireyn.cachix.org-1:tlVyFN7CtsDT+ZcLPS+ekFWeT1X6X4OqvWqbBMyIzFA="
    "noctalia.cachix.org-1:pCOR47nnMEo5thcxNDtzWpOxNFQsBRglJzxWPp3dkU4="
    "pre-commit-hooks.cachix.org-1:Pkk3Panw5AW24TOv6kz3PvLhlH8puAsJTBbOPmBo7Rc="

    "claude-code.cachix.org-1:YeXf2aNu7UTX8Vwrze0za1WEDS+4DuI2kVeWEE4fsRk="
    "nixpkgs-unfree.cachix.org-1:hqvoInulhbV4nJ9yJOEr+4wxhDV4xq2d1DK7S6Nqlt4="
  ];
}
