# wlr-which-key keybind discovery for the Niri session.
# Renders the categories in keybind-definitions.nix into the menu, and spells
# out the command for each binding by name. The definitions file owns the
# keys and labels; this file owns the niri actions.
{
  config,
  lib,
  pkgs,
  inputs,
  ...
}: let
  cfg = config.wm.which-key;

  keybindDefs = import ./keybind-definitions.nix {inherit lib;};

  wmCfg = config.wm.niri;

  terminalPkg =
    if wmCfg.terminal == "ghostty"
    then pkgs.ghostty
    else if wmCfg.terminal == "cosmic-term"
    then pkgs.cosmic-term
    else if wmCfg.terminal == "wezterm"
    then pkgs.wezterm
    else pkgs.ghostty;

  # The terminal option value is also the executable name.
  terminalCmd = "${terminalPkg}/bin/${wmCfg.terminal}";

  walkerBin = "${inputs.walker.packages.${pkgs.stdenv.hostPlatform.system}.default}/bin/walker";

  # Extract just the key without modifiers; the menu runs under a single
  # modifier layer, so the label is the bare key.
  stripModifiers = key: let
    parts = lib.splitString "+" key;
  in
    lib.toLower (lib.last parts);

  categoryEntries = category: commandFor:
    lib.mapAttrsToList (name: bind: {
      key = stripModifiers bind.key;
      inherit (bind) desc;
      cmd = commandFor name;
    })
    category.bindings;

  dirToSubmenu = actionName: actionCfg: dir: let
    dirKeys = keybindDefs.directions.${dir};
    dirLabel =
      if dir == "left"
      then "Left"
      else if dir == "right"
      then "Right"
      else if dir == "up"
      then "Up"
      else "Down";
  in {
    key = lib.toLower dirKeys.colemak;
    desc = "${lib.replaceStrings ["{direction}"] [dirLabel] actionCfg.desc} ${actionCfg.descNote}";
    cmd = "niri msg action ${actionName}-${dir}";
  };

  buildNavigationSubmenu = let
    inherit (keybindDefs.categories.navigation) actions;
    focusEntries =
      (lib.concatMap (dir: [
        (dirToSubmenu "focus-column" actions.focus dir)
      ]) ["left" "right"])
      ++ (lib.concatMap (dir: [
        (dirToSubmenu "focus-window" actions.focus dir)
      ]) ["down" "up"]);
    moveEntries =
      (lib.concatMap (dir: [
        (dirToSubmenu "move-column" actions.move dir)
      ]) ["left" "right"])
      ++ (lib.concatMap (dir: [
        (dirToSubmenu "move-window" actions.move dir)
      ]) ["down" "up"]);
    monitorFocusEntries = lib.concatMap (dir: [
      (dirToSubmenu "focus-monitor" actions.focus-monitor dir)
    ]) ["left" "down" "up" "right"];
    monitorMoveEntries = lib.concatMap (dir: [
      (dirToSubmenu "move-column-to-monitor" actions.move-monitor dir)
    ]) ["left" "down" "up" "right"];
  in
    focusEntries
    ++ moveEntries
    ++ monitorFocusEntries
    ++ monitorMoveEntries
    ++ [
      {
        key = "Home";
        desc = "Focus First Column";
        cmd = "niri msg action focus-column-first";
      }
      {
        key = "End";
        desc = "Focus Last Column";
        cmd = "niri msg action focus-column-last";
      }
    ];

  buildCategorySubmenu = category:
    categoryEntries category (name:
      if name == "terminal"
      then terminalCmd
      else if name == "terminal-safe"
      then "${terminalCmd} -e ${pkgs.fish}/bin/fish"
      else if name == "herdr"
      then "${terminalCmd} -e ${pkgs.herdr}/bin/herdr"
      else if name == "launcher"
      then "walker"
      else if name == "close"
      then "niri msg action close-window"
      else if name == "float"
      then "niri msg action toggle-window-floating"
      else if name == "float-tiling"
      then "niri msg action switch-focus-between-floating-and-tiling"
      else if name == "fullscreen"
      then "niri msg action maximize-column"
      else if name == "fullscreen-window"
      then "niri msg action fullscreen-window"
      else if name == "center"
      then "niri msg action center-column"
      else if name == "center-visible"
      then "niri msg action center-visible-columns"
      else if name == "cycle-width"
      then "niri msg action switch-preset-column-width"
      else if name == "cycle-height"
      then "niri msg action switch-preset-window-height"
      else if name == "reset-height"
      then "niri msg action reset-window-height"
      else if name == "consume-left"
      then "niri msg action consume-or-expel-window-left"
      else if name == "consume-right"
      then "niri msg action consume-or-expel-window-right"
      else if name == "consume-into"
      then "niri msg action consume-window-into-column"
      else if name == "expel-from"
      then "niri msg action expel-window-from-column"
      else "true");

  workspaceCommand = name:
    if name == "prev"
    then "niri msg action focus-workspace-up"
    else if name == "next"
    then "niri msg action focus-workspace-down"
    else if name == "move-prev"
    then "niri msg action move-column-to-workspace-up"
    else if name == "move-next"
    then "niri msg action move-column-to-workspace-down"
    else if name == "shift-up"
    then "niri msg action move-workspace-up"
    else if name == "shift-down"
    then "niri msg action move-workspace-down"
    else if name == "prev-alt"
    then "niri msg action focus-workspace-up"
    else if name == "next-alt"
    then "niri msg action focus-workspace-down"
    else if name == "previous"
    then "bash -c 'niri msg action toggle-overview 2>/dev/null & ironbar bar main toggle-visible 2>/dev/null & wait'"
    else "true";

  screenshotCommand = name:
    if name == "selection"
    then "niri msg action screenshot"
    else if name == "fullscreen"
    then "niri msg action screenshot-screen"
    else if name == "window"
    then "niri msg action screenshot-window"
    else "true";

  systemCommand = name:
    if name == "lock"
    then "loginctl lock-session"
    else if name == "quit" || name == "quit-alt"
    then "niri msg action quit"
    else if name == "power-monitors"
    then "niri msg action power-off-monitors"
    else if name == "idle-inhibitor"
    then "stasis-toggle"
    else if name == "debug-tint"
    then "niri msg action toggle-debug-tint"
    else if name == "emergency"
    then "${terminalCmd} -e ${pkgs.bash}/bin/bash --norc -c 'touch /tmp/.nixos-emergency-mode && exec bash --norc'"
    else if name == "overview"
    then "bash -c 'niri msg action toggle-overview 2>/dev/null & ironbar bar main toggle-visible 2>/dev/null & wait'"
    else "true";

  utilityCommand = name:
    if name == "clipboard"
    then "${walkerBin} --modules clipboard"
    else if name == "emoji"
    then "${walkerBin} --modules emoji"
    else "true";

  menu =
    lib.mapAttrsToList (catName: category: {
      inherit (category) key;
      desc = category.title;
      submenu =
        if catName == "navigation"
        then buildNavigationSubmenu
        else if catName == "workspaces"
        then categoryEntries category workspaceCommand
        else if catName == "screenshots"
        then categoryEntries category screenshotCommand
        else if catName == "system"
        then categoryEntries category systemCommand
        else if catName == "utilities"
        then categoryEntries category utilityCommand
        else buildCategorySubmenu category;
    })
    keybindDefs.categories;
in {
  options.wm.which-key = {
    enable = lib.mkEnableOption "wlr-which-key keybind discovery";
  };

  config = lib.mkIf cfg.enable {
    home.packages = [pkgs.wlr-which-key];

    xdg.configFile."wlr-which-key/niri.yaml".text = lib.generators.toYAML {} {
      font = "${config.stylix.fonts.sansSerif.name} 14";
      background = "#${config.lib.stylix.colors.base00}";
      border = "#${config.lib.stylix.colors.base0D}";
      color = "#${config.lib.stylix.colors.base05}";
      anchor = "center";
      corner_r = 12;
      padding = 20;
      inherit menu;
    };
  };
}
