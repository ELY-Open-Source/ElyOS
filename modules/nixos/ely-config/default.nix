# ely.config (PRD 4.6, T69): ely-configd, the system configuration channel that alone changes /etc/nixos, builds and switches the system, and the daily background upgrade through it (docs/elyd.md section 6, TASKS.md D73).
{
  config,
  lib,
  pkgs,
  elyPackages,
  ...
}:
let
  busName = "org.elyos.Config";
in
{
  options.ely.config.enable = lib.mkEnableOption "ely-configd, the system configuration channel, with a daily background upgrade";

  config = lib.mkIf config.ely.config.enable {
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
          </policy>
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
            ExecStart = "${elyPackages.elyd}/bin/ely-configd";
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
  };
}
