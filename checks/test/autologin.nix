# ely.desktop.autoLogin.user: a user becomes greetd's one-time initial_session, null boots to agreety, "" fails evaluation; greetd always restarts.
{
  pkgs,
  lib,
  self,
}:
let
  greetd =
    user:
    let
      inherit
        (lib.nixosSystem {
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
        })
        config
        ;
    in
    {
      inherit (config.services.greetd) settings;
      restart = config.systemd.services.greetd.serviceConfig.Restart or null;
    };
  forced = value: builtins.tryEval (builtins.deepSeq value value);
in
if pkgs.stdenv.hostPlatform.isLinux then
  pkgs.runCommand "test-autologin"
    {
      withUser = builtins.toJSON (greetd "alice");
      withoutUser = builtins.toJSON (greetd null);
      emptyUserEvaluates = builtins.toJSON (forced (greetd "").settings).success;
      nativeBuildInputs = [ pkgs.jq ];
    }
    ''
      echo "with alice: $withUser"
      echo "with null: $withoutUser"
      echo "with \"\" evaluates: $emptyUserEvaluates"
      jq -e '.settings.initial_session.user == "alice" and (.settings.initial_session.command | test("ely-session$"))' <<<"$withUser"
      jq -e '(.settings | has("initial_session") | not) and (.settings.default_session.command | test("/bin/agreety --cmd .*ely-session$"))' <<<"$withoutUser"
      jq -e '.settings.default_session.user == "greeter"' <<<"$withoutUser"
      jq -e '.restart == "on-success"' <<<"$withUser"
      jq -e '.restart == "on-success"' <<<"$withoutUser"
      test "$emptyUserEvaluates" = false
      touch $out
    ''
else
  null
