{pkgs, ...}: {
  config = {
    # Enable global MCP server configuration via programs.mcp
    # OpenCode will use this via enableMcpIntegration
    programs.mcp = {
      enable = true;

      # Define MCP servers globally
      servers = {
        nix-language-server = {
          command = "${pkgs.mcp-language-server}/bin/mcp-language-server";
          # The MCP client starts a local server in the active workspace (and
          # `cwd` defaults to it), so `.` roots nixd at the checkout being
          # edited instead of pinning every session to the primary.
          args = [
            "--workspace"
            "."
            "--lsp"
            "nixd"
          ];
        };

        nixos = {
          command = "${pkgs.mcp-nixos}/bin/mcp-nixos";
          args = [];
        };
      };
    };

    # Provide MCP packages globally for all AI assistants
    home.packages = [
      pkgs.mcp-nixos
      pkgs.mcp-language-server
    ];
  };
}
