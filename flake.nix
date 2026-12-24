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
    # Its releases are behind its main branch, which has the 7.3 kernel and reads the firmware at boot.
    nixos-apple-silicon = {
      url = "github:nix-community/nixos-apple-silicon";
      inputs.nixpkgs.follows = "nixpkgs";
    };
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
    # ElyOffice's own flake on its default branch, which wraps its release AppImages (x86_64 only); `nix flake update elyoffice` takes its latest (TASKS.md D78).
    elyoffice = {
      url = "github:ELY-Open-Source/ElyOffice";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # OmaPixIcon, the user's MIT pixel icon set, which ely-icons renders in ElyOS's palette (TASKS.md D33, D42).
    omapixicon = {
      url = "github:Raiden-MeixElysia/OmaPixIcon/c6372387874b3a9f591916670f69712dee508f78";
      flake = false;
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
      nixos-apple-silicon,
      lanzaboote,
      elyterminal,
      elyoffice,
      omapixicon,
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
            # The VM tests' driver, without the loss of long command output (TASKS.md T79d).
            pkgs = nixpkgs.legacyPackages.${system}.extend (
              _: prev: {
                nixos-test-driver = prev.nixos-test-driver.overrideAttrs (old: {
                  patches = (old.patches or [ ]) ++ [ ./checks/lib/test-driver-output.patch ];
                });
              }
            );
            inherit lib self;
          };
        }
      );
      # The Rust workspace in pkgs/ (D29 (3), D36); Linux only, as its programs run on ElyOS. ely-icons in the default tokens' palette, which the desktop module re-renders in its own (D80); ely-office is ElyOffice's own package, with the types its apps open (D77).
      packages =
        lib.genAttrs
          [
            "x86_64-linux"
            "aarch64-linux"
          ]
          (
            system:
            let
              pkgs = import nixpkgs {
                inherit system;
                overlays = [ rust-overlay.overlays.default ];
              };
            in
            import ./pkgs { inherit pkgs crane elyterminal; }
            // {
              ely-icons = pkgs.callPackage ./pkgs/ely-icons {
                src = omapixicon;
                colors = "${(import ./design { inherit pkgs lib; }).omarchyTheme}/theme/colors.toml";
              };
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
            ./modules/nixos/ely-cache
            ./modules/nixos/ely-config
            ./modules/nixos/ely-desktop
            ./modules/nixos/ely-kernel
            ./modules/nixos/ely-mcp
            ./modules/nixos/ely-nvidia
            ./modules/nixos/ely-skills
            ./modules/nixos/ely-storage
          ];
          _module.args.elyPackages = self.packages.${pkgs.stdenv.hostPlatform.system};
        };
      # Imported in place of the default module on an Apple Silicon Mac (PRD 4.6, TASKS.md D89): nixos-apple-silicon's kernel, boot chain and firmware loading.
      nixosModules.apple-silicon = {
        imports = [
          nixos-apple-silicon.nixosModules.default
          self.nixosModules.default
        ];
        nixpkgs.hostPlatform = "aarch64-linux";
        hardware.asahi.enable = true;
      };
      nixosConfigurations = {
        vm = lib.nixosSystem {
          specialArgs = { inherit self; };
          modules = [ ./hosts/vm ];
        };
        # The same machine on ARM (PRD 4.6).
        vm-aarch64 = lib.nixosSystem {
          specialArgs = { inherit self; };
          modules = [
            ./hosts/vm
            { nixpkgs.hostPlatform = lib.mkForce "aarch64-linux"; }
          ];
        };
        # The installation medium (PRD 4.2).
        iso = lib.nixosSystem {
          specialArgs = { inherit self; };
          modules = [ ./hosts/iso ];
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
