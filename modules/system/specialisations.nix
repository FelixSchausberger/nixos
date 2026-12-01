# Specialisations are per-toplevel variations of one host: each builds its own
# system closure that inherits the parent except for the fields below.
# Performance profiles are build-time settings (kernel parameters and sysctls
# in modules/system/performance-profiles.nix), not runtime systemd targets, so
# selecting a profile costs a full closure.
# Rule of thumb: ≤3 specialisations per host keeps heap usage under 2.5 GB.
{
  lib,
  config,
  ...
}: {
  # Generate NixOS specialisations from hostConfig.specialisations
  # Note: hostConfig.specialisations option is defined in hosts/shared.nix
  config.specialisation =
    lib.mapAttrs (_: spec: {
      inheritParentConfig = true;
      configuration = {
        # Override WM list if specified
        hostConfig.wms = lib.mkIf (spec.wms != null) (lib.mkForce spec.wms);

        # Apply performance profile
        hostConfig.performanceProfile = lib.mkForce spec.profile;

        # Apply extra configuration (which can include imports internally)
        imports = [spec.extraConfig];
      };
    })
    config.hostConfig.specialisations;
}
