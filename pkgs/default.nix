# ElyOS's Rust workspace (Cargo.toml here), built with crane on the toolchain rust-toolchain.toml names (D36).
{
  pkgs,
  crane,
  elyterminal,
}:
let
  inherit (pkgs) lib;
  craneLib = (crane.mkLib pkgs).overrideToolchain (
    p: p.rust-bin.fromRustupToolchainFile ./rust-toolchain.toml
  );
  # elyd embeds its schema files (elyd/schema).
  src = lib.cleanSourceWith {
    src = ./.;
    filter = path: type: craneLib.filterCargoSources path type || lib.hasSuffix ".sql" path;
  };
  # GPUI links these and opens the GL and Vulkan loaders at run time, which find the system's drivers.
  runtimeLibraries = with pkgs; [
    fontconfig
    freetype
    libGL
    libxkbcommon
    vulkan-loader
    wayland
    libx11
    libxcb
  ];
  # ely-gpui-pre keeps crates.io's published Cargo.toml.orig in each crate, a name `cargo package` refuses.
  vendor =
    src:
    craneLib.vendorCargoDeps {
      inherit src;
      overrideVendorGitCheckout =
        _: drv:
        drv.overrideAttrs (old: {
          postPatch = (old.postPatch or "") + "find . -name Cargo.toml.orig -delete\n";
        });
    };
  common = {
    pname = "ely-workspace";
    version = "0.1.0";
    inherit src;
    cargoVendorDir = vendor src;
    strictDeps = true;
    nativeBuildInputs = [ pkgs.pkg-config ];
    buildInputs = runtimeLibraries;
  };
  cargoArtifacts = craneLib.buildDepsOnly common;
in
{
  ely-gpui-probe = craneLib.buildPackage (
    common
    // craneLib.crateNameFromCargoToml { cargoToml = ./ely-gpui-probe/Cargo.toml; }
    // {
      inherit cargoArtifacts;
      cargoExtraArgs = "--locked --package ely-gpui-probe";
      postFixup = ''
        patchelf --add-rpath ${lib.makeLibraryPath runtimeLibraries} $out/bin/ely-gpui-probe
      '';
      passthru = {
        clippy = craneLib.cargoClippy (
          common
          // {
            inherit cargoArtifacts;
            cargoClippyExtraArgs = "--all-targets -- --deny warnings";
          }
        );
        fmt = craneLib.cargoFmt { inherit (common) pname version src; };
      };
    }
  );
  elyd = craneLib.buildPackage (
    common
    // craneLib.crateNameFromCargoToml { cargoToml = ./elyd/Cargo.toml; }
    // {
      inherit cargoArtifacts;
      cargoExtraArgs = "--locked --package elyd";
      meta.mainProgram = "elyd";
    }
  );
  ely-finetune = pkgs.callPackage ./ely-finetune { };
  ely-sdk-python = pkgs.callPackage ./ely-sdk/python { };
  ely-sdk-typescript = pkgs.callPackage ./ely-sdk/typescript { };
  ely-terminal = import ./ely-terminal {
    inherit
      lib
      craneLib
      vendor
      runtimeLibraries
      ;
    inherit (pkgs)
      pkg-config
      makeWrapper
      curl
      xdg-utils
      bashInteractive
      coreutils
      fish
      git
      ncurses
      xvfb
      zsh
      ;
    src = elyterminal;
  };
}
