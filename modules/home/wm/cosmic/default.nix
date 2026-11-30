{inputs, ...}: {
  imports = [
    inputs.cosmic-manager.homeManagerModules.cosmic-manager
    ./cosmic-applets.nix
    ./cosmic-compositor.nix
    ./cosmic-files.nix
    ./cosmic-panels.nix
    ./cosmic-shortcuts.nix
    ./cosmic-term.nix
    ./cosmic-wallpapers.nix
    # The awww wallpaper daemon is not imported here: cosmic-wallpapers owns
    # the wallpaper and importing both would duplicate the layer surface.
    (import ../shared/wl-gammarelay.nix "cosmic-session.target") # Screen color temperature manager
    ../shared/satty.nix # Screenshot tool
    (import ../shared/stasis.nix "cosmic-session.target") # Wayland idle manager with media detection
  ];

  programs.bash = {
    enable = true;

    # Auto-start cosmic when logging into TTY1
    bashrcExtra = ''
      # Check if on TTY1 and start cosmic-session if necessary
      if [[ -z $DISPLAY ]] && [[ $(tty) = /dev/tty1 ]]; then
        pidof mylock > /dev/null || exec cosmic-session
      fi
    '';
  };

  programs = {
    cosmic-ext-ctl.enable = true; # CLI for COSMIC Desktop configuration management
    cosmic-ext-tweaks.enable = true; # A tweaking tool for the COSMIC desktop
  };

  wayland.desktopManager.cosmic = {
    enable = true;
    resetFiles = true;
  };
}
