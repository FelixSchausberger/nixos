# Shared keybinding schema for the Niri session. The keybind renderer
# (modules/home/wm/niri/keybinds.nix) reads directions from here, and the
# which-key menu (modules/home/wm/shared/wlr-which-key.nix) renders the
# categories, so the menu cannot document a binding the session does not have.
_: let
  # Directional key mappings for the three input layouts. The renderer
  # generates one bind per layout for every action, so all three work.
  directions = {
    left = {
      colemak = "N";
      vim = "H";
      arrow = "Left";
    };
    right = {
      colemak = "O";
      vim = "L";
      arrow = "Right";
    };
    up = {
      colemak = "I";
      vim = "K";
      arrow = "Up";
    };
    down = {
      colemak = "E";
      vim = "J";
      arrow = "Down";
    };
  };
in {
  inherit directions;

  # Category-based keybind definitions. Each binding carries the key suffix
  # and the label shown in the menu; the command for it lives in
  # wlr-which-key.nix, keyed by the binding name.
  categories = {
    applications = {
      title = "Applications";
      key = "a";
      bindings = {
        terminal = {
          key = "T";
          desc = "Open Terminal";
        };
        terminal-safe = {
          key = "Shift+T";
          desc = "Open Terminal (Safe Mode)";
        };
        herdr = {
          key = "A";
          desc = "Open AI Agent Terminal (herdr)";
        };
        launcher = {
          key = "D";
          desc = "Application Launcher (walker)";
        };
      };
    };

    window = {
      title = "Window Management";
      key = "w";
      bindings = {
        close = {
          key = "Q";
          desc = "Close Window";
        };
        float = {
          key = "V";
          desc = "Toggle Floating";
        };
        float-tiling = {
          key = "Shift+V";
          desc = "Switch Focus Between Floating and Tiling";
        };
        fullscreen = {
          key = "F";
          desc = "Fullscreen / Maximize Column";
        };
        fullscreen-window = {
          key = "Shift+F";
          desc = "Fullscreen Window / Maximize Window";
        };
        center = {
          key = "C";
          desc = "Center Window / Column";
        };
        center-visible = {
          key = "Ctrl+C";
          desc = "Center Visible Columns";
        };
        cycle-width = {
          key = "R";
          desc = "Cycle Column Width / Cycle Next";
        };
        cycle-height = {
          key = "Shift+R";
          desc = "Cycle Window Height / Cycle Previous";
        };
        reset-height = {
          key = "Ctrl+R";
          desc = "Reset Window Height";
        };
        consume-left = {
          key = "BracketLeft";
          desc = "Consume/Expel Window Left";
        };
        consume-right = {
          key = "BracketRight";
          desc = "Consume/Expel Window Right";
        };
        consume-into = {
          key = "Comma";
          desc = "Consume into Column";
        };
        expel-from = {
          key = "Period";
          desc = "Expel from Column";
        };
      };
    };

    navigation = {
      title = "Navigation";
      key = "n";
      # Directional bindings are generated programmatically from `directions`.
      actions = {
        focus = {
          modifier = "";
          desc = "Focus {direction}";
          descNote = "(N/H/←)";
        };
        move = {
          modifier = "Ctrl+";
          desc = "Move Window {direction}";
          descNote = "(Ctrl+N/H/←)";
        };
        focus-monitor = {
          modifier = "Shift+";
          desc = "Focus Monitor {direction}";
          descNote = "(Shift+N/H/←)";
        };
        move-monitor = {
          modifier = "Ctrl+Shift+";
          desc = "Move to Monitor {direction}";
          descNote = "(Ctrl+Shift+N/H/←)";
        };
      };
    };

    workspaces = {
      title = "Workspaces";
      key = "space";
      bindings = {
        prev = {
          key = "P";
          desc = "Previous Workspace";
        };
        next = {
          key = "N";
          desc = "Next Workspace";
        };
        move-prev = {
          key = "K";
          desc = "Move Window to Previous Workspace";
        };
        move-next = {
          key = "J";
          desc = "Move Window to Next Workspace";
        };
        shift-up = {
          key = "U";
          desc = "Move Workspace Up";
        };
        shift-down = {
          key = "D";
          desc = "Move Workspace Down";
        };
        prev-alt = {
          key = "B";
          desc = "Previous Workspace (e-1)";
        };
        next-alt = {
          key = "F";
          desc = "Next Workspace (e+1)";
        };
        previous = {
          key = "T";
          desc = "Previous Workspace (Tab)";
        };
        # Numeric workspaces 1-9 generated programmatically
      };
    };

    screenshots = {
      title = "Screenshots";
      key = "p";
      bindings = {
        selection = {
          key = "S";
          desc = "Screenshot Selection";
        };
        fullscreen = {
          key = "F";
          desc = "Screenshot Full Screen";
        };
        window = {
          key = "W";
          desc = "Screenshot Window";
        };
      };
    };

    system = {
      title = "System";
      key = "x";
      bindings = {
        lock = {
          key = "L";
          desc = "Lock Screen";
        };
        quit = {
          key = "Q";
          desc = "Quit Window Manager";
        };
        quit-alt = {
          key = "X";
          desc = "Quit Window Manager (Ctrl+Alt+Del)";
        };
        power-monitors = {
          key = "P";
          desc = "Power Off Monitors";
        };
        idle-inhibitor = {
          key = "Z";
          desc = "Toggle Idle Inhibitor";
        };
        debug-tint = {
          key = "D";
          desc = "Toggle Debug Tint / Test Notification";
        };
        emergency = {
          key = "E";
          desc = "Emergency Shell / Clear Notifications";
        };
        overview = {
          key = "O";
          desc = "Toggle Overview + Bar";
        };
      };
    };

    utilities = {
      title = "Utilities";
      key = "u";
      bindings = {
        clipboard = {
          key = "V";
          desc = "Clipboard History (walker)";
        };
        emoji = {
          key = "Period";
          desc = "Emoji Picker (walker)";
        };
      };
    };
  };
}
