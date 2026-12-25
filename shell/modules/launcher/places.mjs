// Open-Meteo's place search for the settings' weather place (docs/design.md section 8, TASKS.md D96): the request's URL and the reply read into the places to choose from.

const COUNT = 6;

/** The request for the places called name; name is all it carries. */
export function url(endpoint, name) {
  return `${endpoint}?name=${encodeURIComponent(name)}&count=${COUNT}&language=zh`;
}

// The body as JSON; the engine's own message may quote the body, so it is not in this one's.
function json(body) {
  try {
    return JSON.parse(body);
  } catch (error) {
    throw new Error("it is not JSON", { cause: error });
  }
}

function degrees(value, name, most) {
  if (typeof value !== "number" || Math.abs(value) > most) throw new Error(`${name} is not a number of degrees up to ${most}`);
  return Math.round(value * 100) / 100;
}

/**
 * The reply's places as {value, region}: value is what ely.desktop.weather.location takes, its coordinates to the 2 decimals the forecast's request carries;
 * region names what the place lies in, to tell places of one name apart. A reply that found none has no results, only the time it took; anything malformed throws, with a message that quotes none of it.
 */
export function parse(body) {
  const reply = json(body);
  if (reply?.error || (reply?.results === undefined && typeof reply?.generationtime_ms !== "number")) throw new Error("it is no search's reply");
  const { results = [] } = reply;
  if (!Array.isArray(results)) throw new Error("results is not a list");
  return results.slice(0, COUNT).map((place) => {
    const { name, latitude, longitude, admin2, admin1, country } = place ?? {};
    if (typeof name !== "string" || name.trim() === "") throw new Error("a place has no name");
    const within = [admin2, admin1, country].filter((part, i, all) => typeof part === "string" && part !== "" && all.indexOf(part) === i);
    return {
      value: { latitude: degrees(latitude, "latitude", 90), longitude: degrees(longitude, "longitude", 180), name },
      region: within.join(" · "),
    };
  });
}
