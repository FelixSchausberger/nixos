_: {
  programs.direnv = {
    enable = true;
    nix-direnv.enable = true;

    config.global = {
      hide_env_diff = true;
      log_filter = "Renewed cache|cache invalidated|Falling back|taking a while|could not";
    };
  };
}
