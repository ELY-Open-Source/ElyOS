# ely.boot (PRD 1, 4.2, 4.5, 4.6, T67, T68, T77): the boot menu names ElyOS and stays hidden until a key is held (TASKS.md D83); each new generation gets boot counting, so one that does not reach multi-user.target in its tries is marked bad and the previous one boots (TASKS.md D72); Secure Boot with lanzaboote, which signs a unified kernel image of each generation and systemd-boot; the keys are made on the first boot, handed to systemd-boot, which enrolls them in the firmware on the next boot, together with Microsoft's for option ROMs (TASKS.md D71).
{ config, lib, ... }:
let
  tries = 3;
in
{
  options.ely.boot.secureBoot.enable =
    lib.mkEnableOption "Secure Boot with lanzaboote, its keys made and enrolled on the first boots";

  config = lib.mkMerge [
    {
      system.nixos.distroName = "ElyOS";
      boot = {
        loader = {
          timeout = lib.mkDefault 0;
          systemd-boot.bootCounting = {
            enable = true;
            inherit tries;
          };
        };
        lanzaboote.bootCounting.initialTries = tries;
      };
      systemd.targets.boot-complete.after = [ "multi-user.target" ];
    }
    (lib.mkIf config.ely.boot.secureBoot.enable {
      boot.loader.systemd-boot.enable = lib.mkForce false;
      boot.lanzaboote = {
        enable = true;
        pkiBundle = "/var/lib/sbctl";
        autoGenerateKeys.enable = true;
        autoEnrollKeys = {
          enable = true;
          autoReboot = true;
        };
      };
    })
  ];
}
