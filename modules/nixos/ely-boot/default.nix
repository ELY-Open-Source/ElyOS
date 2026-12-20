# ely.boot (PRD 1, 4.2, T67): Secure Boot with lanzaboote, which signs a unified kernel image of each generation and systemd-boot; the keys are made on the first boot, handed to systemd-boot, which enrolls them in the firmware on the next boot, together with Microsoft's for option ROMs (TASKS.md D71).
{ config, lib, ... }:
{
  options.ely.boot.secureBoot.enable =
    lib.mkEnableOption "Secure Boot with lanzaboote, its keys made and enrolled on the first boots";

  config = lib.mkIf config.ely.boot.secureBoot.enable {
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
  };
}
