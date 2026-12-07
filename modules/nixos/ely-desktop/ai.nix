# ely.desktop.ai: the AI providers the ai-panel talks to (OpenAI-compatible chat completions), handed to the shell as /etc/ely/ai.json; cloud keys stay in the Secret Service keyring.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.ely.desktop.ai;
  names = lib.attrNames cfg.providers;
  # The shell reads this path; it follows system switches like /etc/ely/shell.
  configEtc = "ely/ai.json";
  shellConfig = {
    providers = lib.optionals cfg.enable (
      map (name: {
        inherit name;
        inherit (cfg.providers.${name}) kind endpoint model;
      }) names
    );
    defaultProvider = if cfg.enable then cfg.defaultProvider else null;
    inherit (cfg) localOnly;
    # docs/design.md section 11: a reply with no first chunk within 60 seconds ends as ai.error.timeout.
    firstChunkTimeoutMs = 60000;
    inherit (cfg)
      curl
      secretTool
      receiveLimit
      eventLimit
      ;
  };
  # Quickshell 0.3.2 keeps all curl output of a request, so past these characters it ends as interrupted; a long reply is well under a megabyte of events.
  receiveLimit = 4 * 1024 * 1024;
  eventLimit = 1024 * 1024;
in
{
  options.ely.desktop.ai = {
    enable = lib.mkEnableOption "the AI integration of the desktop";
    providers = lib.mkOption {
      type = lib.types.attrsOf (
        lib.types.submodule {
          options = {
            kind = lib.mkOption {
              type = lib.types.enum [
                "local"
                "cloud"
              ];
              description = ''
                Where requests to this provider go, shown on every reply: "local" computes on this machine, "cloud" sends the conversation away.
                Only "cloud" providers get the Authorization header, with the key the shell reads from the Secret Service keyring:
                `secret-tool store --label='ElyOS AI <name>' ely-ai-provider <name>`, then paste the key at the prompt.
              '';
            };
            endpoint = lib.mkOption {
              type = lib.types.strMatching "https?://.+";
              example = "http://127.0.0.1:11434/v1";
              description = "Base URL of the OpenAI-compatible API; requests go to <endpoint>/chat/completions.";
            };
            model = lib.mkOption {
              type = lib.types.nonEmptyStr;
              example = "qwen2.5";
              description = "The model name sent with every request.";
            };
          };
        }
      );
      default = { };
      description = "AI providers by name; the panel lists them in name order.";
    };
    defaultProvider = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Provider selected when the shell starts; null selects the first local provider, or the first provider when there is no local one.";
    };
    localOnly = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Whether the panel's \"local only\" switch starts on; while it is on nothing is sent to a cloud provider.";
    };
    secretTool = lib.mkOption {
      type = lib.types.str;
      default = lib.getExe' pkgs.libsecret "secret-tool";
      defaultText = lib.literalExpression "lib.getExe' pkgs.libsecret \"secret-tool\"";
      internal = true;
      description = "The secret-tool the shell runs to read cloud keys; tests replace it to simulate a keyring that hangs or cannot start.";
    };
    curl = lib.mkOption {
      type = lib.types.str;
      default = lib.getExe pkgs.curl;
      defaultText = lib.literalExpression "lib.getExe pkgs.curl";
      internal = true;
      description = "The curl the shell runs for each request; tests replace it to simulate a transfer that is slow to exit.";
    };
    receiveLimit = lib.mkOption {
      type = lib.types.ints.positive;
      default = receiveLimit;
      internal = true;
      description = "Characters of curl output one request may receive in all before it ends as interrupted; tests lower it.";
    };
    eventLimit = lib.mkOption {
      type = lib.types.ints.positive;
      default = eventLimit;
      internal = true;
      description = "Characters one server-sent event may carry before the request ends as interrupted; tests lower it.";
    };
  };

  config = lib.mkIf config.ely.desktop.enable (
    lib.mkMerge [
      {
        assertions = [
          {
            assertion = cfg.defaultProvider == null || builtins.elem cfg.defaultProvider names;
            message = "ely.desktop.ai.defaultProvider \"${toString cfg.defaultProvider}\" is not one of ely.desktop.ai.providers (${lib.concatStringsSep ", " names}).";
          }
        ];
        environment.etc.${configEtc}.text = builtins.toJSON shellConfig;
      }
      (lib.mkIf cfg.enable {
        # gnome-keyring provides org.freedesktop.secrets; a password login through greetd unlocks its login keyring.
        services.gnome.gnome-keyring.enable = true;
        security.pam.services.greetd.enableGnomeKeyring = true;
        environment.systemPackages = [ pkgs.libsecret ];
      })
    ]
  );
}
