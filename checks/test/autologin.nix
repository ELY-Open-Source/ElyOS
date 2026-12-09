# ely.desktop.autoLogin.user: a user becomes greetd's one-time initial_session and keeps Plymouth's own quit, null boots to the login screen (agreety with the greeter off) that takes the boot splash over, "" fails evaluation; greetd always restarts.
{
  pkgs,
  lib,
  self,
}:
let
  greetd =
    user: greeter:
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
                greeter.enable = greeter;
                boot.enable = true;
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
      plymouthQuit = config.systemd.services.plymouth-quit.wantedBy;
      handoff = config.systemd.services ? ely-boot-handoff;
    };
  forced = value: builtins.tryEval (builtins.deepSeq value value);
in
if pkgs.stdenv.hostPlatform.isLinux then
  pkgs.runCommand "test-autologin"
    {
      withUser = builtins.toJSON (greetd "alice" true);
      withoutUser = builtins.toJSON (greetd null true);
      withoutGreeter = builtins.toJSON (greetd null false);
      emptyUserEvaluates = builtins.toJSON (forced (greetd "" true).settings).success;
      nativeBuildInputs = [ pkgs.jq ];
    }
    ''
      echo "with alice: $withUser"
      echo "with null: $withoutUser"
      echo "with null and the greeter off: $withoutGreeter"
      echo "with \"\" evaluates: $emptyUserEvaluates"
      jq -e '.settings.initial_session.user == "alice" and (.settings.initial_session.command | test("ely-session$"))' <<<"$withUser"
      jq -e '(.settings | has("initial_session") | not) and (.settings.default_session.command | test("-ely-greeter-session$"))' <<<"$withoutUser"
      jq -e '.settings.default_session.command | test("-ely-greeter-session$")' <<<"$withUser"
      jq -e '.settings.default_session.user == "greeter"' <<<"$withoutUser"
      jq -e '.settings.default_session.command | test("/bin/agreety --cmd .*ely-session$")' <<<"$withoutGreeter"
      jq -e '.restart == "on-success"' <<<"$withUser"
      jq -e '.restart == "on-success"' <<<"$withoutUser"
      jq -e '(.plymouthQuit | index("multi-user.target")) and (.handoff | not)' <<<"$withUser"
      jq -e '(.plymouthQuit == []) and .handoff' <<<"$withoutUser"
      jq -e '(.plymouthQuit | index("multi-user.target")) and (.handoff | not)' <<<"$withoutGreeter"
      test "$emptyUserEvaluates" = false
      touch $out
    ''
else
  null
