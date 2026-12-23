# ely.nvidia (PRD 4.6, T80): NVIDIA's driver, off by default; elyd's ely-nvidia-driver prints the value for the generation of a machine's cards (TASKS.md D88).
{ config, lib, ... }:
let
  inherit (config.ely.nvidia) driver;
  # The open kernel modules need Turing or later, which are the cards of "stable".
  open = driver == "stable";
in
{
  options.ely.nvidia.driver = lib.mkOption {
    type = lib.types.nullOr (
      lib.types.enum [
        "stable"
        "legacy_580"
      ]
    );
    default = null;
    description = "The branch of NVIDIA's driver: stable for Turing and later cards, legacy_580 for Maxwell to Volta.";
  };

  config = lib.mkIf (driver != null) {
    nixpkgs.config.allowUnfreePackages = [
      "nvidia-x11"
      "nvidia-settings"
    ]
    ++ lib.optional (!open) "nvidia-kernel-modules";
    services.xserver.videoDrivers = [ "nvidia" ];
    hardware.nvidia = {
      branch = driver;
      inherit open;
    };
  };
}
