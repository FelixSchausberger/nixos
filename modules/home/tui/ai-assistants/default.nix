{...}: {
  imports = [
    ./mcp-servers.nix
    ./lsp-config.nix
    ./behaviors.nix
    ./safe-rm.nix
    ./rookery.nix
    ./rex
    ./opencode
    ./opencode/opencode.nix
    ./opencode/store-maintenance.nix
  ];
}
