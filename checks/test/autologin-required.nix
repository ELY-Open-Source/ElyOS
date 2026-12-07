# Enabling ely.desktop without ely.desktop.autoLogin.user must fail evaluation instead of booting to nothing.
{
  pkgs,
  lib,
  self,
}:
let
  failedAssertions =
    user:
    let
      nixos = lib.nixosSystem {
        modules = [
          self.nixosModules.default
          {
            nixpkgs.hostPlatform = pkgs.stdenv.hostPlatform.system;
            system.stateVersion = "26.11";
            ely.desktop = {
              enable = true;
              autoLogin.user = user;
            };
          }
        ];
      };
    in
    map (a: a.message) (
      lib.filter (
        a: !a.assertion && lib.hasInfix "ely.desktop.autoLogin.user" a.message
      ) nixos.config.assertions
    );
in
if pkgs.stdenv.hostPlatform.isLinux then
  pkgs.runCommand "test-autologin-required"
    {
      withoutUser = builtins.toJSON (failedAssertions null);
      withUser = builtins.toJSON (failedAssertions "alice");
    }
    ''
      echo "without a user: $withoutUser"
      echo "with a user: $withUser"
      test "$withoutUser" != "[]"
      test "$withUser" = "[]"
      touch $out
    ''
else
  null
