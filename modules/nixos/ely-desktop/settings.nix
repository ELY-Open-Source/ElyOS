# What the launcher's settings (docs/design.md section 8, TASKS.md D95) read, as /etc/ely/settings.json: whether this system has the configuration channel (ely.config), its owner, and the current values of the options they change.
{
  config,
  options,
  lib,
  elyPackages,
  ...
}:
let
  cfg = config.ely.desktop;
  hasOwner = options.ely.ai.owner.isDefined;
in
{
  config = lib.mkIf cfg.enable {
    environment.etc."ely/settings.json".text = builtins.toJSON {
      # The owner is the one user the channel takes changes from.
      owner = if config.ely.config.enable && hasOwner then config.ely.ai.owner else null;
      bridge = lib.getExe' elyPackages.elyd "ely-settings-bridge";
      places = cfg.weather.placesEndpoint;
      values = {
        idle_lock = cfg.lock.idleSeconds;
        auto_login = cfg.autoLogin.user;
        apps_theme = cfg.appsTheme.enable;
        inherit (cfg) font;
        weather_place = cfg.weather.location;
      };
    };
  };
}
