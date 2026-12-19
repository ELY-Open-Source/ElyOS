# ely.mcp (PRD 2.3, T65): the system MCP registry; each declared server is written to /etc/ely/mcp.json for MCP clients to start (docs/elyd.md section 7).
{
  config,
  lib,
  ...
}:
let
  cfg = config.ely.mcp;
in
{
  options.ely.mcp.servers = lib.mkOption {
    type = lib.types.attrsOf (
      lib.types.submodule {
        options = {
          command = lib.mkOption {
            type = lib.types.str;
            description = "The program an MCP client starts for this server, speaking MCP on its stdin and stdout.";
          };
          args = lib.mkOption {
            type = lib.types.listOf lib.types.str;
            default = [ ];
            description = "The program's arguments.";
          };
        };
      }
    );
    default = { };
    description = "MCP servers by name that applications declare, written to /etc/ely/mcp.json; ely.ai adds elyd's own as ely.";
  };

  config = lib.mkIf (cfg.servers != { }) {
    environment.etc."ely/mcp.json".text = builtins.toJSON { mcpServers = cfg.servers; };
  };
}
