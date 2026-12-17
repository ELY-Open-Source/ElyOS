# ely.desktop.ai: the ai-panel's view of ely.ai as /etc/ely/ai.json, elyd reached through ely-shell-bridge as ely-shell.service (T50, D54); cloud keys stay in the keyring.
{
  config,
  lib,
  pkgs,
  elyPackages,
  ...
}:
let
  cfg = config.ely.desktop.ai;
  ai = config.ely.ai;
  # The panel's name for elyd's own chat model, which a turn reaches by naming no provider.
  builtin = "builtin";
  names = lib.attrNames ai.providers ++ [ builtin ];
  shellConfig = {
    # Without ely.ai there is no elyd to talk to, and the panel shows ai.unavailable.no_provider.
    providers = lib.optionals ai.enable (
      map (name: {
        inherit name;
        inherit (ai.providers.${name}) kind model;
      }) (lib.attrNames ai.providers)
      ++ [
        {
          name = builtin;
          kind = "local";
          model = ai.models.chat.name;
        }
      ]
    );
    inherit builtin;
    inherit (cfg) defaultProvider secretTool bridge;
    systemdRun = lib.getExe' config.systemd.package "systemd-run";
    # docs/design.md section 11: a reply with no first chunk within 60 seconds ends as ai.error.timeout.
    firstChunkTimeoutMs = 60000;
  };
in
{
  options.ely.desktop.ai = {
    defaultProvider = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "The provider selected when the shell starts, one of ely.ai.providers or \"${builtin}\" for elyd's own chat model; null selects the first local provider.";
    };
    secretTool = lib.mkOption {
      type = lib.types.str;
      default = lib.getExe' pkgs.libsecret "secret-tool";
      defaultText = lib.literalExpression "lib.getExe' pkgs.libsecret \"secret-tool\"";
      internal = true;
      description = "The secret-tool the shell runs to read cloud keys; tests replace it to simulate a keyring that hangs or cannot start.";
    };
    bridge = lib.mkOption {
      type = lib.types.str;
      default = lib.getExe' elyPackages.elyd "ely-shell-bridge";
      defaultText = lib.literalExpression "lib.getExe' elyPackages.elyd \"ely-shell-bridge\"";
      internal = true;
      description = "The program the shell runs as ely-shell.service to reach elyd; tests wrap it to hold its output.";
    };
  };

  config = lib.mkIf config.ely.desktop.enable (
    lib.mkMerge [
      {
        # The shell reads this path; it follows system switches like /etc/ely/shell.
        environment.etc."ely/ai.json".text = builtins.toJSON shellConfig;
      }
      (lib.mkIf ai.enable {
        assertions = [
          {
            assertion = !(ai.providers ? ${builtin});
            message = "ely.ai.providers.${builtin}: the ai-panel names elyd's own chat model \"${builtin}\".";
          }
          {
            assertion = cfg.defaultProvider == null || builtins.elem cfg.defaultProvider names;
            message = "ely.desktop.ai.defaultProvider \"${toString cfg.defaultProvider}\" is not one of ${lib.concatStringsSep ", " names}.";
          }
        ];
        ely.ai.apps.ely-shell.scopes = [
          "chat"
          "evolution.manage"
          "intents.read"
        ];
        # The default terminal forwards its shell's commands and asks elyd about its ctl socket's callers (T53).
        ely.ai.apps.${elyPackages.ely-terminal.appId}.scopes = [
          "terminal.events"
          "terminal.ctl"
        ];
        # gnome-keyring provides org.freedesktop.secrets; a password login through greetd unlocks its login keyring.
        services.gnome.gnome-keyring.enable = true;
        security.pam.services.greetd.enableGnomeKeyring = true;
        environment.systemPackages = [ pkgs.libsecret ];
      })
    ]
  );
}
