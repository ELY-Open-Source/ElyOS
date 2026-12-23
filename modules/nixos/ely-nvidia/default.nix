# ely.nvidia (PRD 4.6, T80): NVIDIA's official driver, which every machine with an NVIDIA card gets instead of nouveau (TASKS.md D90): the installer writes the value elyd's ely-nvidia-driver prints for its cards, and a service checks it at each boot.
{
  config,
  lib,
  pkgs,
  elyPackages,
  ...
}:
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
    description = "The branch of NVIDIA's driver: stable for Turing and later cards, legacy_580 for Maxwell to Ada and Hopper, before Blackwell; null on a machine without a card they are for.";
  };

  config = lib.mkMerge [
    (lib.mkIf config.ely.kernel.enable {
      boot.blacklistedKernelModules = [ "nouveau" ];
      # Evaluation cannot see the hardware: a value that is not the one for the cards fails here, with the right one in the log.
      systemd.services.ely-nvidia-check = {
        description = "Check ely.nvidia.driver against the graphics cards";
        wantedBy = [ "multi-user.target" ];
        unitConfig.ConditionPathIsDirectory = "/sys/bus/pci/devices";
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
        };
        path = [ pkgs.jq ];
        script = ''
          choice=$(${elyPackages.elyd}/bin/ely-nvidia-driver /sys/bus/pci/devices ${pkgs.hwdata}/share/hwdata/pci.ids)
          found=$(jq -c .driver <<< "$choice")
          if [ "$found" != ${lib.escapeShellArg (builtins.toJSON driver)} ]; then
            echo ${lib.escapeShellArg "ely.nvidia.driver is ${builtins.toJSON driver}, but this machine's cards need"} "$found" >&2
            exit 1
          fi
        '';
      };
    })
    (lib.mkIf (driver != null) {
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
    })
  ];
}
