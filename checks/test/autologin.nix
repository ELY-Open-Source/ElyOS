# ely.desktop.autoLogin.user: a user becomes greetd's one-time initial_session, null boots to agreety, "" fails evaluation.
{
  pkgs,
  lib,
  self,
}:
let
  greetd =
    user:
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
    }).config.services.greetd.settings;
  forced = value: builtins.tryEval (builtins.deepSeq value value);
in
if pkgs.stdenv.hostPlatform.isLinux then
  pkgs.runCommand "test-autologin"
    {
      withUser = builtins.toJSON (greetd "alice");
      withoutUser = builtins.toJSON (greetd null);
      emptyUserEvaluates = builtins.toJSON (forced (greetd "")).success;
      nativeBuildInputs = [ pkgs.jq ];
    }
    ''
      echo "with alice: $withUser"
      echo "with null: $withoutUser"
      echo "with \"\" evaluates: $emptyUserEvaluates"
      jq -e '.initial_session.user == "alice" and (.initial_session.command | test("ely-session$"))' <<<"$withUser"
      jq -e '(has("initial_session") | not) and (.default_session.command | test("/bin/agreety --cmd .*ely-session$"))' <<<"$withoutUser"
      jq -e '.default_session.user == "greeter"' <<<"$withoutUser"
      test "$emptyUserEvaluates" = false
      touch $out
    ''
else
  null
