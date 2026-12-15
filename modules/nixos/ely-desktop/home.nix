# Gives every normal user ElyOS's user layer (modules/home) through home-manager; a file it would replace is kept with the suffix pre-ely.
{ config, lib, ... }:
{
  config = lib.mkIf config.ely.desktop.enable {
    home-manager = {
      useGlobalPkgs = true;
      backupFileExtension = "pre-ely";
      sharedModules = [ ../../home ];
      users = lib.mapAttrs (_: _: { }) (lib.filterAttrs (_: user: user.isNormalUser) config.users.users);
    };
  };
}
