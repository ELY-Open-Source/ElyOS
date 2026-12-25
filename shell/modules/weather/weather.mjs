// Open-Meteo's forecast for the bar's weather item (docs/design.md section 7, weather): the request URL, the reply read into what the popout shows, and WMO codes to condition keys and icons.

// WMO weather codes as Open-Meteo documents them (open-meteo.com/en/docs), by the key of its condition name and its Material Symbols icon.
const CONDITIONS = [
  [[0], "weather.condition.clear", "clear_day"],
  [[1], "weather.condition.mainly_clear", "partly_cloudy_day"],
  [[2], "weather.condition.partly_cloudy", "partly_cloudy_day"],
  [[3], "weather.condition.overcast", "cloud"],
  [[45, 48], "weather.condition.fog", "foggy"],
  [[51, 53, 55], "weather.condition.drizzle", "rainy_light"],
  [[56, 57], "weather.condition.freezing_drizzle", "weather_mix"],
  [[61, 63, 65], "weather.condition.rain", "rainy"],
  [[66, 67], "weather.condition.freezing_rain", "weather_mix"],
  [[71, 73, 75], "weather.condition.snow", "weather_snowy"],
  [[77], "weather.condition.snow_grains", "grain"],
  [[80, 81, 82], "weather.condition.rain_showers", "rainy_heavy"],
  [[85, 86], "weather.condition.snow_showers", "snowing"],
  [[95, 97], "weather.condition.thunderstorm", "thunderstorm"],
  [[96, 99], "weather.condition.thunderstorm_hail", "weather_hail"],
];

export const DAYS = 5;

// The request for `location` ({latitude, longitude}): coordinates to 2 decimals, the only place data the request carries (docs/design.md section 7, privacy).
export function url(endpoint, location) {
  const query = [
    `latitude=${location.latitude.toFixed(2)}`,
    `longitude=${location.longitude.toFixed(2)}`,
    "current=temperature_2m,weather_code",
    "daily=weather_code,temperature_2m_max,temperature_2m_min",
    "timezone=auto",
    `forecast_days=${DAYS}`,
  ];
  return `${endpoint}?${query.join("&")}`;
}

// Whatever is malformed throws an error that names the field and quotes nothing: the shell logs it, and a reply may hold the place's coordinates.

// A WMO code's condition: the key of its name and its icon; an undocumented code throws.
export function condition(code, name) {
  const found = CONDITIONS.find(([codes]) => codes.includes(code));
  if (found === undefined) throw new Error(`${name} is not a documented WMO code`);
  return { key: found[1], icon: found[2] };
}

// Whole degrees; + 0 turns the -0 of rounding -0.4 into 0.
function degrees(value, name) {
  if (typeof value !== "number" || !Number.isFinite(value)) throw new Error(`${name} is not a number`);
  return Math.round(value) + 0;
}

// A local calendar date from Open-Meteo's "YYYY-MM-DD" (the location's days, timezone=auto).
export function day(text, name) {
  const [year, month, date] = typeof text === "string" && /^\d{4}-\d{2}-\d{2}$/.test(text) ? text.split("-").map(Number) : [];
  const local = new Date(year, month - 1, date);
  if (local.getFullYear() !== year || local.getMonth() !== month - 1 || local.getDate() !== date) throw new Error(`${name} is not a calendar date`);
  return local;
}

// The body as JSON; the engine's own message may quote the body, so it is not in this one's.
function json(body) {
  try {
    return JSON.parse(body);
  } catch (error) {
    throw new Error("it is not JSON", { cause: error });
  }
}

// The reply's body read into {temperature, condition, days: [{date, condition, high, low}]}, temperatures in whole °C; anything missing or malformed throws.
export function parse(body) {
  const reply = json(body);
  const current = reply?.current;
  const daily = reply?.daily;
  if (current === undefined || current === null || daily === undefined || daily === null) throw new Error("it has no current or daily data");
  const lists = ["time", "weather_code", "temperature_2m_max", "temperature_2m_min"].map((name) => {
    const list = daily[name];
    if (!Array.isArray(list) || list.length !== DAYS) throw new Error(`daily.${name} is not a list of ${DAYS}`);
    return list;
  });
  const [times, codes, highs, lows] = lists;
  return {
    temperature: degrees(current.temperature_2m, "current.temperature_2m"),
    condition: condition(current.weather_code, "current.weather_code"),
    days: times.map((time, i) => ({
      date: day(time, `daily.time[${i}]`),
      condition: condition(codes[i], `daily.weather_code[${i}]`),
      high: degrees(highs[i], `daily.temperature_2m_max[${i}]`),
      low: degrees(lows[i], `daily.temperature_2m_min[${i}]`),
    })),
  };
}
