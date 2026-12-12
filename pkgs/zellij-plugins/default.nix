{
  lib,
  callPackage,
  zellij,
}: let
  # Tile version must match the running zellij server (nixpkgs zellij); each
  # plugin's Cargo.lock pins the same version. Bumping zellij therefore means
  # regenerating every lock below and porting the patches, then bumping
  # pluginTileVersion with them. The assertion keeps a bare nixpkgs bump from
  # failing later in cargo with an opaque offline-resolution error.
  pluginTileVersion = "0.46.1";
  tileVersion = zellij.version;
  builder = callPackage ./build-wasm.nix {};
in
  assert lib.assertMsg (zellij.version == pluginTileVersion) ''
    zellij ${zellij.version} needs the plugin set relocked (targets ${pluginTileVersion}):
    regenerate pkgs/zellij-plugins/*.Cargo.lock, port the source patches, then update
    pluginTileVersion in pkgs/zellij-plugins/default.nix to zellij ${zellij.version}.''; {
    # Auto-global plugins (loaded via load_plugins / HM programs.zellij.plugins)
    # The upstream zjstatus-hints project is archived and marked unmaintained;
    # zjhints is its maintained fork, 0.5.x targeting Zellij 0.46.
    zjhints = builder.buildZellijPlugin {
      pname = "zjhints";
      version = "0.5.2";
      owner = "myah-mitchell";
      repo = "zjhints";
      rev = "e22b7ef3fd60a6ba115763d8d603c4879086ffbc";
      hash = "sha256-/uTs2mu3oj5v4pqTL66X5RJxTjfPrlzp4EEZ/VM01tc=";
      cargoLock = ./zjhints.Cargo.lock;
      inherit tileVersion;
      description = "Context-aware Zellij keybinding hints for zjstatus";
      homepage = "https://github.com/myah-mitchell/zjhints";
      license = lib.licenses.mit;
    };
    # On-demand plugins (launched via LaunchOrFocusPlugin keybind)
    # v0.3.1 upstream targets zellij-tile 0.45.1; the local lock and patch port
    # it to the 0.46 API (Text::new became Text::from). Drop both once upstream
    # ships a 0.46 port.
    harpoon = builder.buildZellijPlugin {
      pname = "harpoon";
      version = "0.3.1";
      owner = "Nacho114";
      repo = "harpoon";
      rev = "fd5834a1bb4e076f0a54f6c966a6617247aaf317";
      hash = "sha256-IEZqo6wHkL/7KUaX6rFuXyy6PwW/Dgywam/bgTQEZ0Q=";
      cargoLock = ./harpoon.Cargo.lock;
      cargoPatches = [./harpoon-0.46.patch];
      inherit tileVersion;
      description = "Jumplist for quickly navigating between often-used panes";
      homepage = "https://github.com/Nacho114/harpoon";
      license = lib.licenses.mit;
    };
    zellij-forgot = builder.buildZellijPlugin {
      pname = "zellij-forgot";
      version = "0.4.2";
      owner = "karimould";
      repo = "zellij-forgot";
      rev = "64001df4d23267796c254bc4c0810890fc5af75b";
      hash = "sha256-QS09lC6yyUZA13PHERrdY/phfo1QoHAmRPpQUGL3pP8=";
      cargoLock = ./zellij-forgot.Cargo.lock;
      cargoPatches = [./zellij-forgot.patch];
      inherit tileVersion;
      binaryName = "zellij_forgot";
      description = "Searchable keybind reference for the current mode";
      homepage = "https://github.com/karimould/zellij-forgot";
      license = lib.licenses.mit;
    };
  }
