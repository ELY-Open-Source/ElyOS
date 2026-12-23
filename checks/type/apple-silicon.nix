# The Apple Silicon entry (PRD 4.6, TASKS.md D89) evaluates to a whole system with the desktop, on Asahi's kernel. It is not built: that kernel is in no binary cache.
{
  pkgs,
  lib,
  self,
  ...
}:
let
  inherit
    (self.inputs.nixpkgs.lib.nixosSystem {
      modules = [
        self.nixosModules.apple-silicon
        {
          system.stateVersion = "26.11";
          boot.loader.systemd-boot.enable = true;
          fileSystems."/" = {
            device = "/dev/disk/by-label/nixos";
            fsType = "ext4";
          };
          ely = {
            desktop.enable = true;
            kernel.enable = true;
          };
        }
      ];
    })
    config
    ;
  kernel = lib.getName config.boot.kernelPackages.kernel;
in
assert lib.assertMsg (kernel == "linux-asahi") "the system runs ${kernel}";
pkgs.writeText "apple-silicon" (
  builtins.unsafeDiscardStringContext config.system.build.toplevel.drvPath
)
