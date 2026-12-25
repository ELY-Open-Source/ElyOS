// The weather item's Open-Meteo request and reply (shell/modules/weather/weather.mjs): checked here because verify's node-test runs tools/lib/*.test.mjs.
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { test } from "node:test";
import { brokenReplies } from "./broken-replies.mjs";
import { condition, DAYS, day, parse, url } from "../../shell/modules/weather/weather.mjs";

const strings = JSON.parse(readFileSync(new URL("../../shell/strings/zh_CN.json", import.meta.url), "utf8"));
// Every code of Open-Meteo's WMO table (open-meteo.com/en/docs).
const documented = [0, 1, 2, 3, 45, 48, 51, 53, 55, 56, 57, 61, 63, 65, 66, 67, 71, 73, 75, 77, 80, 81, 82, 85, 86, 95, 96, 97, 99];

function reply(overrides = {}) {
  return {
    current: { time: "2026-12-11T14:30", temperature_2m: 7.6, weather_code: 3 },
    daily: {
      time: ["2026-12-11", "2026-12-12", "2026-12-13", "2026-12-14", "2026-12-15"],
      weather_code: [3, 61, 0, 71, 95],
      temperature_2m_max: [9.4, 8.5, 11, 2.2, 6],
      temperature_2m_min: [3.5, -0.4, -2.5, -6.6, 1],
    },
    ...overrides,
  };
}

test("the request carries the coordinates to 2 decimals and asks for the current weather and 5 days", () => {
  assert.equal(
    url("https://api.open-meteo.com/v1/forecast", { latitude: 31.23041, longitude: -121.4737 }),
    "https://api.open-meteo.com/v1/forecast?latitude=31.23&longitude=-121.47&current=temperature_2m,weather_code&daily=weather_code,temperature_2m_max,temperature_2m_min&timezone=auto&forecast_days=5",
  );
  assert.match(url("http://127.0.0.1:8411/v1/forecast", { latitude: 0, longitude: 180 }), /\?latitude=0\.00&longitude=180\.00&/);
});

test("every documented WMO code has a condition with text and an icon; others throw", () => {
  for (const code of documented) {
    const found = condition(code);
    assert.equal(typeof strings[found.key], "string", `code ${code}: ${found.key}`);
    assert.match(found.icon, /^[a-z_]+$/);
  }
  for (const code of [-1, 4, 50, 98, 100, null, "0", undefined]) assert.throws(() => condition(code, "weather_code"), { message: "weather_code is not a documented WMO code" });
});

test("a reply reads into whole degrees, conditions and the location's calendar days", () => {
  const read = parse(JSON.stringify(reply()));
  assert.equal(read.temperature, 8);
  assert.equal(read.condition.key, "weather.condition.overcast");
  assert.equal(read.days.length, DAYS);
  assert.deepEqual(
    read.days.map((d) => [d.date.getFullYear(), d.date.getMonth() + 1, d.date.getDate(), d.condition.key, d.high, d.low]),
    [
      [2026, 12, 11, "weather.condition.overcast", 9, 4],
      [2026, 12, 12, "weather.condition.rain", 9, 0],
      [2026, 12, 13, "weather.condition.clear", 11, -2],
      [2026, 12, 14, "weather.condition.snow", 2, -7],
      [2026, 12, 15, "weather.condition.thunderstorm", 6, 1],
    ],
  );
  assert.equal(String(read.days[1].low), "0");
});

test("a reply with anything missing or malformed throws", () => {
  const bad = [
    "not json",
    "null",
    JSON.stringify({ daily: reply().daily }),
    JSON.stringify({ current: reply().current }),
    JSON.stringify(reply({ current: { temperature_2m: null, weather_code: 3 } })),
    JSON.stringify(reply({ current: { temperature_2m: 7, weather_code: 42 } })),
    JSON.stringify(reply({ daily: { ...reply().daily, time: reply().daily.time.slice(1) } })),
    JSON.stringify(reply({ daily: { ...reply().daily, temperature_2m_min: [1, 2, null, 4, 5] } })),
    JSON.stringify(reply({ daily: { ...reply().daily, time: ["2026-12-11T00:00", "2026-12-12", "2026-12-13", "2026-12-14", "2026-12-15"] } })),
  ];
  for (const body of bad) assert.throws(() => parse(body), undefined, body);
});

test("a day is the calendar date written, not shifted by the time zone", () => {
  const date = day("2026-01-01");
  assert.deepEqual([date.getFullYear(), date.getMonth(), date.getDate(), date.getHours()], [2026, 0, 1, 0]);
});

test("a date that is not on the calendar throws", () => {
  for (const text of ["2026-02-30", "2026-13-01", "2026-00-10", "2026-04-31", "2026-01-00"]) assert.throws(() => day(text, "time"), { message: "time is not a calendar date" }, text);
  assert.equal(day("2028-02-29").getDate(), 29);
});

test("a date is a string: what only turns into one throws", () => {
  for (const value of [["2026-12-11"], 20261211, null]) assert.throws(() => day(value, "time"), { message: "time is not a calendar date" });
});

test("whatever is wrong with a reply, the error is one of the module's own and quotes none of it", () => {
  const field = "(current\\.temperature_2m|daily\\.temperature_2m_(max|min)\\[[0-4]\\])";
  const messages = [
    /^it is not JSON$/,
    /^it has no current or daily data$/,
    /^daily\.(time|weather_code|temperature_2m_max|temperature_2m_min) is not a list of 5$/,
    new RegExp(`^${field} is not a number$`),
    /^(current\.weather_code|daily\.weather_code\[[0-4]\]) is not a documented WMO code$/,
    /^daily\.time\[[0-4]\] is not a calendar date$/,
  ];
  for (const body of brokenReplies(reply(), ["current.time"])) {
    assert.throws(() => parse(body), (error) => messages.some((message) => message.test(error.message)), body);
  }
});
