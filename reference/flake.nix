{
  description = "Comparison-only VM running the caelestia shell as its README installs it; never part of ElyOS, see tools/reference.mjs";

  # As caelestia-shell's README (Installation, Nix) and the dots' README (Manual installation) give them.
  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs/nixos-unstable";
    caelestia-shell = {
      url = "github:caelestia-dots/shell";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    caelestia-dots = {
      url = "github:caelestia-dots/caelestia";
      flake = false;
    };
  };

  outputs =
    {
      nixpkgs,
      caelestia-shell,
      caelestia-dots,
      ...
    }:
    {
      nixosConfigurations.reference = nixpkgs.lib.nixosSystem {
        specialArgs = { inherit caelestia-shell caelestia-dots; };
        modules = [ ./vm.nix ];
      };
    };
}
