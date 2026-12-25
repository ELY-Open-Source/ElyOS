// Open-Meteo's place search as the settings read it (shell/modules/launcher/places.mjs): the request carries the name only, a reply becomes places that can be told apart, and a malformed one throws.
import assert from "node:assert/strict";
import { test } from "node:test";
import { brokenReplies } from "./broken-replies.mjs";
import { parse, url } from "../../shell/modules/launcher/places.mjs";

const ENDPOINT = "https://places.test/v1/search";
const SHANGHAI = { id: 1796236, name: "上海", latitude: 31.22222, longitude: 121.45806, country: "中国", admin1: "上海市", admin2: "上海市" };

test("the request carries the name, whatever is in it, and nothing else of the user's", () => {
  for (const name of ["上海", "a&count=99", "São Paulo, BR", "?#%"]) {
    const asked = new URL(url(ENDPOINT, name));
    assert.deepEqual(Object.fromEntries(asked.searchParams), { name, count: "6", language: "zh" });
  }
});

test("a place takes its coordinates to 2 decimals and the names around it once each", () => {
  assert.deepEqual(parse(JSON.stringify({ results: [SHANGHAI] })), [{ value: { latitude: 31.22, longitude: 121.46, name: "上海" }, region: "上海市 · 中国" }]);
});

test("a place without a province or a country is one still", () => {
  const { name, latitude, longitude, country } = SHANGHAI;
  assert.equal(parse(JSON.stringify({ results: [{ name, latitude, longitude, country }] }))[0].region, "中国");
  assert.equal(parse(JSON.stringify({ results: [{ name, latitude, longitude }] }))[0].region, "");
});

test("a search that found nothing has no results", () => {
  assert.deepEqual(parse('{"generationtime_ms":0.1673}'), []);
  assert.deepEqual(parse('{"results":[]}'), []);
});

test("no more places than asked for are listed", () => {
  assert.equal(parse(JSON.stringify({ results: Array(7).fill(SHANGHAI) })).length, 6);
});

test("the ends of the earth are places, what lies beyond is malformed", () => {
  const at = (latitude, longitude) => JSON.stringify({ results: [{ ...SHANGHAI, latitude, longitude }] });
  assert.equal(parse(at(-90, 180)).length, 1);
  for (const [latitude, longitude] of [[90.001, 0], [-91, 0], [0, 180.001], [0, -181]]) {
    assert.throws(() => parse(at(latitude, longitude)), undefined, `${latitude}, ${longitude}`);
  }
});

test("a malformed reply throws", () => {
  for (const body of ["", "null", "false", "[]", "7", "{}", '{"error":true,"reason":"no"}', '{"generationtime_ms":0.1,"error":true}', '{"results":{}}', JSON.stringify({ results: [{ ...SHANGHAI, latitude: "31" }] }), JSON.stringify({ results: [{ ...SHANGHAI, longitude: null }] }), JSON.stringify({ results: [{ ...SHANGHAI, name: " " }] })]) {
    assert.throws(() => parse(body), undefined, body);
  }
});

test("whatever is wrong with a reply, the error is one of the module's own and quotes none of it", () => {
  const messages = ["it is not JSON", "it is no search's reply", "results is not a list", "a place has no name", "latitude is not a number of degrees up to 90", "longitude is not a number of degrees up to 180"];
  for (const body of brokenReplies({ results: [SHANGHAI] }, ["results.0.id", "results.0.name", "results.0.country", "results.0.admin1", "results.0.admin2"])) {
    assert.throws(() => parse(body), (error) => messages.includes(error.message), body);
  }
  for (const name of [null, 7, "", { latitude: 31.22 }, ["上海"]]) assert.throws(() => parse(JSON.stringify({ results: [{ ...SHANGHAI, name }] })), { message: "a place has no name" });
});

test("what a place lies in is named by text only", () => {
  for (const admin1 of [7, ["浙江"], { toString: 1 }]) assert.equal(parse(JSON.stringify({ results: [{ ...SHANGHAI, admin1 }] }))[0].region, "上海市 · 中国");
});
