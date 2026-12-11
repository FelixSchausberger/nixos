{...}: {
  imports = [
    ./mcp-servers.nix
    ./lsp-config.nix
    ./behaviors.nix
    ./safe-rm.nix
    ./rex
    ./rexume
    ./opencode
    ./opencode/opencode.nix
    ./opencode/store-maintenance.nix
  ];
}
