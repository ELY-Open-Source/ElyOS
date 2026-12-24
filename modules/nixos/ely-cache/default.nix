# ely.cache (PRD 4.2, 4.6, T83): the binary cache .github/workflows/cache.yml pushes ElyOS's own packages and systems to, so a machine downloads them instead of compiling them (TASKS.md D34).
{ config, lib, ... }:
let
  inherit (config.ely) cache;
in
{
  options.ely.cache = lib.mkOption {
    type = lib.types.nullOr (
      lib.types.submodule {
        options = {
          url = lib.mkOption {
            type = lib.types.strMatching "https?://.+";
            example = "https://example.cachix.org";
            description = "The cache's address.";
          };
          publicKey = lib.mkOption {
            type = lib.types.strMatching ".+:.+";
            example = "example.cachix.org-1:<base64>";
            description = "The key the cache's paths are signed with, added to the ones this system's Nix trusts for every cache.";
          };
        };
      }
    );
    default = null;
    description = "The binary cache with ElyOS's own packages, asked besides the ones Nix already uses; null for none.";
  };

  config.nix.settings = lib.mkIf (cache != null) {
    substituters = [ cache.url ];
    trusted-public-keys = [ cache.publicKey ];
  };
}
