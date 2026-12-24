# ely.config (PRD 4.6, T69): ely-configd, the system configuration channel that alone changes /etc/nixos, builds and switches the system, and the daily background upgrade through it (docs/elyd.md section 6, TASKS.md D73, D94); ely.packages, the programs its settings install.
{
  config,
  options,
  lib,
  pkgs,
  elyPackages,
  ...
}:
let
  busName = "org.elyos.Config";
  # Who may propose changes; without an owner no one, and the channel serves the background upgrade only.
  proposers =
    lib.optional options.ely.ai.owner.isDefined config.ely.ai.owner
    ++ lib.optional config.ely.ai.enable "elyd";
  # The signals carry the user's settings, so only these users get them.
  listeners = [ "root" ] ++ proposers;
  # What `Apply` has polkit ask; it fills in $(id) and $(closure).
  polkitAction = pkgs.writeTextDir "share/polkit-1/actions/org.elyos.config.policy" ''
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE policyconfig PUBLIC "-//freedesktop//DTD PolicyKit Policy Configuration 1.0//EN" "http://www.freedesktop.org/standards/PolicyKit/1/policyconfig.dtd">
    <policyconfig>
      <action id="org.elyos.config.apply">
        <description>应用系统配置</description>
        <message>输入管理员密码，应用配置改动 #$(id)。系统立即切换至新版本，失败自动恢复原版本。版本路径：$(closure)</message>
        <defaults>
          <allow_any>auth_admin</allow_any>
          <allow_inactive>auth_admin</allow_inactive>
          <allow_active>auth_admin</allow_active>
        </defaults>
      </action>
    </policyconfig>
  '';
in
{
  options.ely = {
    config.enable = lib.mkEnableOption "ely-configd, the system configuration channel, with a daily background upgrade";
    packages = lib.mkOption {
      type = lib.types.listOf (lib.types.strMatching "[A-Za-z0-9_+'-]+(\\.[A-Za-z0-9_+'-]+)*");
      default = [ ];
      example = [ "blender" ];
      description = "The nixpkgs packages to install, by attribute path.";
    };
  };

  config = lib.mkMerge [
    {
      environment.systemPackages = map (
        name: lib.attrByPath (lib.splitString "." name) (throw "ely.packages: nixpkgs has no ${name}") pkgs
      ) config.ely.packages;
    }
    (lib.mkIf config.ely.config.enable {
      environment = {
        etc."ely/settings-schema.json".text = builtins.toJSON (
          import ./settings-schema.nix {
            inherit lib;
            # The host flake turns the channel on: a switch that removed its service would stop it halfway.
            options = removeAttrs options.ely [ "config" ];
          }
        );
        systemPackages = [ polkitAction ];
      };
      security.polkit.enable = true;
      nix.settings.experimental-features = [
        "nix-command"
        "flakes"
      ];
      services.dbus.packages = [
        (pkgs.writeTextDir "share/dbus-1/system.d/${busName}.conf" ''
          <!DOCTYPE busconfig PUBLIC "-//freedesktop//DTD D-BUS Bus Configuration 1.0//EN" "http://www.freedesktop.org/standards/dbus/1.0/busconfig.dtd">
          <busconfig>
            <policy user="root">
              <allow own="${busName}"/>
            </policy>
            <policy context="default">
              <allow send_destination="${busName}"/>
              <deny receive_sender="${busName}" receive_type="signal"/>
            </policy>
            ${lib.concatMapStrings (user: ''
              <policy user="${user}">
                <allow receive_sender="${busName}" receive_type="signal"/>
              </policy>
            '') listeners}
          </busconfig>
        '')
      ];
      systemd = {
        services = {
          ely-configd = {
            description = "ElyOS system configuration channel";
            wantedBy = [ "multi-user.target" ];
            # A switch it runs itself must not stop it before it moves main; a new version starts with the next boot.
            restartIfChanged = false;
            path = [
              pkgs.git
              config.nix.package
            ];
            serviceConfig = {
              Type = "dbus";
              BusName = busName;
              ExecStart = "${elyPackages.elyd}/bin/ely-configd ${toString proposers}";
              StateDirectory = "ely-configd";
            };
          };
          ely-upgrade = {
            description = "ElyOS background upgrade";
            after = [ "ely-configd.service" ];
            requires = [ "ely-configd.service" ];
            serviceConfig = {
              Type = "oneshot";
              # Upgrade returns once the input is updated; fetching it may take long.
              ExecStart = "${config.systemd.package}/bin/busctl call --timeout=1h ${busName} /org/elyos/Config ${busName} Upgrade";
            };
          };
        };
        timers.ely-upgrade = {
          wantedBy = [ "timers.target" ];
          timerConfig = {
            OnCalendar = "daily";
            Persistent = true;
          };
        };
      };
    })
  ];
}
