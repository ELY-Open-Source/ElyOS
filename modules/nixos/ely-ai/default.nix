# ely.ai (PRD 2.2, T47): elyd, the system service that alone writes /ely and serves org.elyos.Ely on the system bus (docs/elyd.md); /ely's owners and modes come from ely.storage.
{
  config,
  lib,
  pkgs,
  elyPackages,
  ...
}:
let
  cfg = config.ely.ai;
  busName = "org.elyos.Ely";
in
{
  options.ely.ai = {
    enable = lib.mkEnableOption "elyd, the AI service that owns /ely";
    owner = lib.mkOption {
      type = lib.types.str;
      example = "ely";
      description = "The user /ely belongs to; elyd denies calls from every other UID.";
    };
    apps = lib.mkOption {
      type = lib.types.attrsOf (
        lib.types.submodule {
          options.scopes = lib.mkOption {
            type = lib.types.listOf lib.types.str;
            description = "The scopes of docs/elyd.md section 2 this application ID is granted.";
          };
        }
      );
      default = { };
      description = "Application IDs and their scopes, handed to elyd as /etc/ely/apps.json.";
    };
  };

  config = lib.mkIf cfg.enable {
    environment.etc."ely/apps.json".text = builtins.toJSON (lib.mapAttrs (_: app: app.scopes) cfg.apps);
    services.dbus.packages = [
      (pkgs.writeTextDir "share/dbus-1/system.d/${busName}.conf" ''
        <!DOCTYPE busconfig PUBLIC "-//freedesktop//DTD D-BUS Bus Configuration 1.0//EN" "http://www.freedesktop.org/standards/dbus/1.0/busconfig.dtd">
        <busconfig>
          <policy user="elyd">
            <allow own="${busName}"/>
          </policy>
          <policy context="default">
            <allow send_destination="${busName}"/>
          </policy>
        </busconfig>
      '')
    ];
    systemd.services.elyd = {
      description = "ElyOS AI service";
      wantedBy = [ "multi-user.target" ];
      restartTriggers = [ config.environment.etc."ely/apps.json".source ];
      unitConfig.RequiresMountsFor = "/ely";
      serviceConfig = {
        Type = "dbus";
        BusName = busName;
        ExecStart = "${lib.getExe elyPackages.elyd} ${cfg.owner}";
        User = "elyd";
        Group = "elyd";
        UMask = "0077";
        ProtectSystem = "strict";
        ReadWritePaths = [ "/ely" ];
        ProtectHome = true;
        PrivateTmp = true;
        NoNewPrivileges = true;
      };
    };
  };
}
