_: {
  programs.direnv = {
    enable = true;
    # The HM module adds the shell hooks; the lorri env is applied by direnv
    # inside .envrc.
    enableBashIntegration = true;
    enableFishIntegration = true;
    nix-direnv.enable = true;

    config.global = {
      hide_env_diff = true;
      log_filter = "Renewed cache|cache invalidated|Falling back|taking a while|could not";
    };
  };
}
