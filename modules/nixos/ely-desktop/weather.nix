# ely.desktop.weather: the place the top bar's weather item shows (docs/design.md section 7, weather), handed to the shell as /etc/ely/weather.json; with no location the shell sends no request.
{ config, lib, ... }:
let
  cfg = config.ely.desktop.weather;
in
{
  options.ely.desktop.weather = {
    location = lib.mkOption {
      type = lib.types.nullOr (
        lib.types.submodule {
          options = {
            latitude = lib.mkOption {
              type = lib.types.numbers.between (-90) 90;
              example = 31.23;
              description = "Latitude in degrees, north positive; sent rounded to 2 decimals.";
            };
            longitude = lib.mkOption {
              type = lib.types.numbers.between (-180) 180;
              example = 121.47;
              description = "Longitude in degrees, east positive; sent rounded to 2 decimals.";
            };
            name = lib.mkOption {
              type = lib.types.nonEmptyStr;
              example = "上海";
              description = "The place's name, shown in the weather popout; it is not sent.";
            };
          };
        }
      );
      default = null;
      description = ''
        Where the weather comes from. When set, the shell asks Open-Meteo (open-meteo.com, no key, data under CC BY 4.0) for the current weather
        and a 5-day forecast at start and every 30 minutes; Open-Meteo sees these coordinates and this machine's IP address. null sends nothing.
      '';
    };
    endpoint = lib.mkOption {
      type = lib.types.strMatching "https?://.+";
      default = "https://api.open-meteo.com/v1/forecast";
      internal = true;
      description = "Open-Meteo's forecast API; tests replace it with a local stub.";
    };
    placesEndpoint = lib.mkOption {
      type = lib.types.strMatching "https?://.+";
      default = "https://geocoding-api.open-meteo.com/v1/search";
      internal = true;
      description = "Open-Meteo's place search, which the launcher's settings ask when the user searches for a place; tests replace it with a local stub.";
    };
    interval = lib.mkOption {
      type = lib.types.ints.positive;
      default = 30 * 60;
      internal = true;
      description = "Seconds between requests; tests shorten it.";
    };
  };

  config = lib.mkIf config.ely.desktop.enable {
    environment.etc."ely/weather.json".text = builtins.toJSON {
      inherit (cfg) location endpoint interval;
    };
  };
}
