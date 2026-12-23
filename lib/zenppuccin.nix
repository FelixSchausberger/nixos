# Shared Zenppuccin theme data for Zen Browser:
# - `prefs` are the eleven mod preferences with the fleet's choices (Mocha,
#   mauve accent, medium translucency) and upstream defaults for the rest.
# - `imports` are the top-level CSS import lines the theme expects in each
#   profile's chrome/userChrome.css and chrome/userContent.css.
# - `cssFiles` are the files copied into <profile>/chrome/zenppuccin/. They
#   must be real copies, not symlinks: about: pages run sandboxed and cannot
#   follow symlinks out of the profile (upstream MAINTAINING.md).
{
  prefs = {
    "zenppuccin.accent" = "mauve";
    "zenppuccin.dark-flavor" = "mocha";
    "zenppuccin.latte-contrast" = false;
    "zenppuccin.translucency" = "medium";
    "zenppuccin.settings-translucency" = "same";
    "zenppuccin.little-window-translucency" = "same";
    "zenppuccin.keep-space-gradients" = false;
    "zenppuccin.icon-color" = "accent";
    "zenppuccin.active-tab-bar" = true;
    "zenppuccin.essentials-ring" = false;
    "zenppuccin.media-expand" = "hover";
  };

  imports = {
    userChrome = ''@import "zenppuccin/userChrome.css";'';
    userContent = ''@import "zenppuccin/userContent.css";'';
  };

  cssFiles = [
    "userChrome.css"
    "userContent.css"
    "theme/frappe.css"
    "theme/latte-contrast.css"
    "theme/latte.css"
    "theme/macchiato.css"
    "theme/mocha.css"
    "theme/tokens.css"
  ];
}
