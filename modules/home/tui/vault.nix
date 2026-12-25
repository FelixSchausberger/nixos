{
  inputs,
  lib,
  ...
}: {
  options.modules.home.tui.vault = {
    # Terminal tooling reaches the Obsidian vault on the data pool directly.
    # The canonical store is the vault directory synced over Syncthing; no
    # WebDAV/FUSE mount stands in between.
    path = lib.mkOption {
      type = lib.types.str;
      default = inputs.self.lib.defaults.paths.obsidianVault;
      description = "Path terminal tooling uses to reach the Obsidian vault";
    };
  };
}
