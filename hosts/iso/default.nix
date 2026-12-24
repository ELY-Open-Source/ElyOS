# The installation medium (PRD 4.2, T82): nixpkgs' installation CD that boots straight into the desktop as its user nixos, with the local models on it; built with `nix build .#nixosConfigurations.iso.config.system.build.isoImage`.
{
  self,
  config,
  lib,
  pkgs,
  modulesPath,
  ...
}:
{
  imports = [
    (modulesPath + "/installer/cd-dvd/installation-cd-base.nix")
    self.nixosModules.default
    ./nvidia.nix
  ];

  nixpkgs.hostPlatform = "x86_64-linux";
  system.stateVersion = "26.11";
  image.baseName = lib.mkForce "elyos-${config.system.nixos.label}-${pkgs.stdenv.hostPlatform.system}";

  # Its module does not build for the latest kernel yet.
  boot.supportedFilesystems.zfs = lib.mkForce false;

  ely = {
    kernel.enable = true;
    desktop = {
      enable = true;
      autoLogin.user = "nixos";
      lock.idleSeconds = null;
    };
    ai = {
      enable = true;
      owner = "nixos";
      # TASKS.md D47 and docs/elyd.md section 5.
      models = {
        # /ely is in memory here.
        link = true;
        chat = {
          name = "Qwen2.5-1.5B-Instruct Q4_K_M";
          license = "Apache-2.0";
          file = pkgs.fetchurl {
            url = "https://huggingface.co/Qwen/Qwen2.5-1.5B-Instruct-GGUF/resolve/91cad51170dc346986eccefdc2dd33a9da36ead9/qwen2.5-1.5b-instruct-q4_k_m.gguf";
            hash = "sha256-ahouttFWIr88loVyBjUbqX4a8Www16dO44lw5DTpQH4=";
          };
        };
        embedding = {
          name = "Qwen3-Embedding-0.6B Q8_0";
          license = "Apache-2.0";
          file = pkgs.fetchurl {
            url = "https://huggingface.co/Qwen/Qwen3-Embedding-0.6B-GGUF/resolve/370f27d7550e0def9b39c1f16d3fbaa13aa67728/Qwen3-Embedding-0.6B-Q8_0.gguf";
            hash = "sha256-BlB8e0JohGnE5ymLCh4W3v8GyvKRzwpbJ4wwgknD5Dk=";
          };
          dim = 1024;
        };
      };
    };
  };
  # The medium's user has an empty password: the lock and the login screen take any text, as both send none that is empty.
  security.pam.services = lib.genAttrs [ "ely-lock" "greetd" ] (_: {
    allowNullPassword = true;
  });
}
