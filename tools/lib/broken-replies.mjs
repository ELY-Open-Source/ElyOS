// Replies of Open-Meteo gone wrong, for the tests of what reads them (weather.test.mjs, launcher-places.test.mjs).

// None of these is a value either reply has anywhere, and each holds what no log may: a place's name or coordinates.
const WRONG = [null, "上海 31.22, 121.46", ["上海", 31.22], { latitude: 31.22, longitude: 121.46, place: "上海" }];

function paths(value, at = []) {
  const below = typeof value === "object" ? Object.entries(value).flatMap(([key, child]) => paths(child, [...at, key])) : [];
  return at.length === 0 ? below : [at, ...below];
}

/** Bodies that are not JSON, and reply with each of its values in turn put wrong, save those at the paths unread, which its reader takes as they come. */
export function brokenReplies(reply, unread) {
  const bodies = ["", "上海 31.22, 121.46", '{"name":"上海","latitude":31.22,"longitude":121.46', ...WRONG.map((wrong) => JSON.stringify(wrong))];
  for (const path of paths(reply)) {
    if (unread.includes(path.join("."))) continue;
    for (const wrong of WRONG) {
      const broken = structuredClone(reply);
      const last = path.at(-1);
      path.slice(0, -1).reduce((value, key) => value[key], broken)[last] = wrong;
      bodies.push(JSON.stringify(broken));
    }
  }
  return bodies;
}
