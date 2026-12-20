{
  description = "ElyOS desktop shell";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";
    home-manager = {
      url = "github:nix-community/home-manager/release-26.11";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    rust-overlay = {
      url = "github:oxalica/rust-overlay";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    crane.url = "github:ipetkov/crane";
    disko = {
      url = "github:nix-community/disko";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    impermanence.url = "github:nix-community/impermanence";
    # v1.2.0, the release D45 names.
    lanzaboote = {
      url = "github:nix-community/lanzaboote/v1.2.0";
      inputs = {
        nixpkgs.follows = "nixpkgs";
        crane.follows = "crane";
        rust-overlay.follows = "rust-overlay";
      };
    };
    # ELYTerminal v0.2.10, the release on the GPUI and component revs pkgs/Cargo.toml pins (D29 (2)).
    elyterminal = {
      url = "github:ELY-Open-Source/ELYTerminal/ae0ff9e452b5884900e3a764b7e6fb94fed37fd7";
      flake = false;
    };
    # ElyOffice's default branch on 2026-12-20; its flake wraps the v0.1.16 release AppImages, x86_64 only (TASKS.md T71).
    elyoffice = {
      url = "github:ELY-Open-Source/ElyOffice/83ed693fef47dc1c69b66e766ad029d50193bd5e";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    {
      self,
      nixpkgs,
      home-manager,
      rust-overlay,
      crane,
      disko,
      impermanence,
      lanzaboote,
      elyterminal,
      elyoffice,
    }:
    let
      inherit (nixpkgs) lib;
      systems = [
        "x86_64-linux"
        "aarch64-linux"
        "aarch64-darwin"
      ];
      stages = [
        "lint"
        "type"
        "build"
        "test"
        "rule"
      ];
    in
    {
      # checks/<stage>/<name>.nix -> checks.<system>."<stage>-<name>": a function of { pkgs, lib, self } returning a derivation, or null where it does not apply (`if pkgs.stdenv.hostPlatform.isLinux then <drv> else null`), which leaves no entry.
      checks = lib.genAttrs systems (
        system:
        import ./checks/collect.nix {
          dir = ./checks;
          inherit stages;
          args = {
            pkgs = nixpkgs.legacyPackages.${system};
            inherit lib self;
          };
        }
      );
      # The Rust workspace in pkgs/ (D29 (3), D36); Linux only, as its programs run on ElyOS. ely-office is ElyOffice's own package, with the types its apps open (D77).
      packages =
        lib.genAttrs
          [
            "x86_64-linux"
            "aarch64-linux"
          ]
          (
            system:
            import ./pkgs {
              pkgs = import nixpkgs {
                inherit system;
                overlays = [ rust-overlay.overlays.default ];
              };
              inherit crane elyterminal;
            }
            // lib.optionalAttrs (elyoffice.packages ? ${system}) {
              ely-office = elyoffice.packages.${system}.ely-office.overrideAttrs {
                passthru.types = "${elyoffice}/packaging/types.tsv";
              };
            }
          );
      formatter = lib.genAttrs systems (system: nixpkgs.legacyPackages.${system}.nixfmt);
      nixosModules.default =
        { pkgs, ... }:
        {
          imports = [
            home-manager.nixosModules.home-manager
            disko.nixosModules.disko
            impermanence.nixosModules.impermanence
            lanzaboote.nixosModules.lanzaboote
            ./modules/nixos/ely-ai
            ./modules/nixos/ely-boot
            ./modules/nixos/ely-config
            ./modules/nixos/ely-desktop
            ./modules/nixos/ely-kernel
            ./modules/nixos/ely-mcp
            ./modules/nixos/ely-skills
            ./modules/nixos/ely-storage
          ];
          _module.args.elyPackages = self.packages.${pkgs.stdenv.hostPlatform.system};
        };
      nixosConfigurations = {
        vm = lib.nixosSystem {
          specialArgs = { inherit self; };
          modules = [ ./hosts/vm ];
        };
        preview = lib.nixosSystem {
          specialArgs = { inherit self; };
          modules = [
            ./hosts/vm
            ./hosts/vm/preview.nix
          ];
        };
      };
    };
}
