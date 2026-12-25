// The options the launcher's settings change (shell/modules/launcher/settings.mjs) against the ones the NixOS modules declare and the texts there are, and how a change goes on with the bridge's lines.
import assert from "node:assert/strict";
import { readdirSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { test } from "node:test";
import { adopted, choices, chosen, ended, news, next, OPTIONS, refusalKey, same, valueText } from "../../shell/modules/launcher/settings.mjs";

const root = join(import.meta.dirname, "../..");
const strings = JSON.parse(readFileSync(join(root, "shell/strings/zh_CN.json"), "utf8"));
const desktop = join(root, "modules/nixos/ely-desktop");
const modules = readdirSync(desktop)
  .filter((name) => name.endsWith(".nix"))
  .map((name) => readFileSync(join(desktop, name), "utf8"))
  .join("\n");

const PLACE = { latitude: 31.22, longitude: 121.46, name: "上海" };

/** The variables of the text with this key. */
function variables(key) {
  assert.ok(key in strings, `no text for ${key}`);
  return [...strings[key].matchAll(/\{([a-z_]+)\}/g)].map((match) => match[1]);
}

test("every option has its text, its value in /etc/ely/settings.json and choices with texts that take their values", () => {
  for (const option of OPTIONS) {
    assert.deepEqual(variables(option.label), []);
    const path = option.path.slice(1).join("\\.");
    assert.match(modules, new RegExp(path === option.id ? `inherit \\(cfg\\) ${path};` : `\\b${option.id} = cfg\\.${path};`));
    const offered = option.id === "weather_place" ? [PLACE, null] : choices(option.id, "alice");
    assert.ok(offered.length > 1);
    const texts = offered.map((value) => {
      const { key, values, text } = valueText(option.id, value);
      if (text !== undefined) return text;
      assert.deepEqual(variables(key).sort(), Object.keys(values).sort());
      return key + JSON.stringify(values);
    });
    assert.equal(new Set(texts).size, offered.length);
  }
});

test("the fonts offered are the ones the option takes", () => {
  const taken = /options\.ely\.desktop\.font = [\s\S]*?enum \[([^\]]*)\]/.exec(modules)[1];
  assert.deepEqual(choices("font", "alice"), [null, ...[...taken.matchAll(/"([^"]+)"/g)].map((match) => match[1])]);
});

test("a place is the same as one of its name and coordinates only", () => {
  assert.ok(same(PLACE, { name: "上海", longitude: 121.46, latitude: 31.22 }));
  assert.ok(same(null, null) && same(600, 600) && same("LXGW WenKai", "LXGW WenKai"));
  for (const other of [null, { ...PLACE, name: "浦东" }, { ...PLACE, latitude: 29.33 }, { ...PLACE, longitude: 121.06 }]) assert.ok(!same(PLACE, other) && !same(other, PLACE));
});

test("a place the system has already been given meanwhile leaves the change nothing to do", () => {
  const change = next(chosen("weather_place", null, PLACE), { proposed: { id: 3, from: { ...PLACE } } });
  assert.deepEqual([change.stage, change.error.key], ["refused", "settings.error.stale"]);
});

test("two places of one name are told apart by where they are, any others by their names", () => {
  const other = { ...PLACE, latitude: 29.33, longitude: 121.06 };
  assert.deepEqual(valueText("weather_place", PLACE, other), { text: `${PLACE.name} · ${PLACE.latitude}, ${PLACE.longitude}` });
  assert.deepEqual(valueText("weather_place", other, PLACE), { text: `${PLACE.name} · 29.33, 121.06` });
  assert.deepEqual(valueText("weather_place", PLACE, { ...other, name: "北京" }), { text: PLACE.name });
  assert.deepEqual(valueText("weather_place", PLACE, null), { text: PLACE.name });
});

test("no layer but an option's has choices", () => {
  assert.equal(choices("settings", "alice"), undefined);
  assert.equal(choices("change", "alice"), undefined);
});

test("the idle time is told in minutes, and as another when it is none", () => {
  assert.deepEqual(valueText("idle_lock", 120), { key: "settings.idle_lock.minutes", values: { minutes: 2 } });
  assert.equal(valueText("idle_lock", 90).key, "settings.idle_lock.other");
});

test("a login of any user is on", () => {
  assert.equal(valueText("auto_login", "bob").key, "settings.value.on");
  assert.equal(valueText("auto_login", null).key, "settings.value.off");
});

test("an invalid proposal is out of date only when it is applied", () => {
  assert.equal(refusalKey("invalid", true), "settings.error.stale");
  assert.equal(refusalKey("invalid", false), "settings.error.refused");
  assert.equal(refusalKey("denied", true), "settings.error.refused");
  assert.equal(refusalKey("busy", true), "settings.error.busy");
  assert.equal(refusalKey("unreachable", false), "settings.error.unreachable");
});

const chose = chosen("idle_lock", null, 600);
/** A line of the bridge about proposal 3. */
const line = (kind, more = {}) => ({ [kind]: { id: 3, detail: "x", ...more } });
const BUILT = line("built", { packages: 2, closure: "/nix/store/system" });
const go = (change, ...messages) => messages.reduce((held, message) => next(held, message), change);

const preparing = go(chose, line("proposed", { from: null }));
const ready = go(preparing, BUILT);
const asking = go(ready, { apply: true });
const STAGES = {
  chosen: chose,
  preparing,
  ready,
  asking,
  severed: go(asking, { lost: true }),
  applying: go(asking, line("applying")),
  discarding: go(ready, { discard: true }),
  refused: go(preparing, line("refused", { error: "busy" })),
  unheard: go(preparing, { lost: true }),
  "discarding unheard": go(preparing, { lost: true }, { discard: true }),
  applied: go(asking, line("applied")),
  failed: go(preparing, line("failed")),
};
const MESSAGES = {
  apply: { apply: true },
  discard: { discard: true },
  withdraw: { withdraw: true },
  proposed: line("proposed", { from: 300 }),
  built: BUILT,
  applying: line("applying"),
  applied: line("applied"),
  failed: line("failed"),
  rejected: line("rejected"),
  lost: { lost: true },
  exited: { exited: true },
};
for (const kind of ["refused", "applyRefused", "rejectRefused"]) {
  for (const error of ["busy", "denied", "failed", "invalid", "unreachable"]) MESSAGES[`${kind} ${error}`] = line(kind, { error });
}
/** The name in STAGES of what a change is; "gone" for null. */
function nameOf(change) {
  if (change === null) return "gone";
  if (change.stage === "preparing" && change.id === 0) return "chosen";
  if (change.unheard) return change.stage === "discarding" ? "discarding unheard" : "unheard";
  return change.stage;
}

// Every stage with every message about its proposal; what is not listed changes nothing.
const PROPOSAL = { applied: "applied", failed: "failed", rejected: "gone" };
const REFUSED_APPLY = { "applyRefused busy": "ready", "applyRefused denied": "ready", "applyRefused failed": "ready", "applyRefused invalid": "refused", "applyRefused unreachable": "ready" };
const TABLE = {
  chosen: { proposed: "preparing", exited: "failed" },
  preparing: { ...PROPOSAL, built: "ready", lost: "unheard", exited: "unheard", "refused busy": "refused", "refused denied": "refused", "refused failed": "refused", "refused invalid": "refused", "refused unreachable": "refused" },
  ready: { ...PROPOSAL, apply: "asking", discard: "discarding" },
  asking: { ...PROPOSAL, ...REFUSED_APPLY, applying: "applying", lost: "severed", exited: "ready" },
  severed: { ...PROPOSAL, ...REFUSED_APPLY, applying: "refused", exited: "ready" },
  applying: { ...PROPOSAL, lost: "refused", exited: "refused" },
  discarding: { ...PROPOSAL, exited: "ready", "rejectRefused busy": "ready", "rejectRefused denied": "ready", "rejectRefused failed": "ready", "rejectRefused invalid": "gone", "rejectRefused unreachable": "ready" },
  refused: { ...PROPOSAL, discard: "discarding" },
  unheard: { ...PROPOSAL, built: "ready", discard: "discarding unheard" },
  "discarding unheard": { ...PROPOSAL, built: "discarding", exited: "unheard", "rejectRefused busy": "unheard", "rejectRefused denied": "unheard", "rejectRefused failed": "unheard", "rejectRefused invalid": "gone", "rejectRefused unreachable": "unheard" },
  applied: {},
  failed: {},
};

test("every stage goes on with every message as the table says", () => {
  assert.deepEqual(Object.keys(TABLE), Object.keys(STAGES));
  for (const [name, change] of Object.entries(STAGES)) {
    assert.equal(nameOf(change), name);
    for (const [kind, message] of Object.entries(MESSAGES)) {
      const after = next(change, message);
      if (kind in TABLE[name]) assert.equal(nameOf(after), TABLE[name][kind], `${name} with ${kind}`);
      else if (kind === "withdraw" && ["asking", "severed"].includes(name)) assert.deepEqual(after, { ...change, withdrawn: true });
      else assert.equal(after, change, `${name} with ${kind}`);
    }
  }
});

test("another proposal's lines change nothing", () => {
  for (const change of Object.values(STAGES)) {
    for (const [kind, message] of Object.entries(MESSAGES)) {
      const [key, told] = Object.entries(message)[0];
      if (told !== true && key !== "proposed") assert.equal(next(change, { [key]: { ...told, id: 4 } }), change, `${nameOf(change)} with ${kind}`);
    }
  }
});

test("a refusal before there is a proposal ends the change", () => {
  assert.equal(go(chose, { refused: { error: "invalid", detail: "x" } }).stage, "failed");
});

test("whatever comes in whatever order, a change ends once, tells the truth and never stays stuck", () => {
  const seen = new Map([[JSON.stringify(chose), chose]]);
  for (const change of seen.values()) {
    for (const [kind, message] of Object.entries(MESSAGES)) {
      const after = next(change, message);
      const told = `${JSON.stringify(change)} with ${kind}`;
      if (ended(change)) assert.equal(after, change, told);
      if (after === null) {
        assert.ok(["rejected", "rejectRefused invalid"].includes(kind), told);
        continue;
      }
      if (after.stage === "applied" && change.stage !== "applied") assert.equal(kind, "applied", told);
      if (after.stage === "ready") assert.notEqual(after.closure, "", told);
      seen.set(JSON.stringify(after), after);
    }
    if (!ended(change)) {
      // A step that waits is over once nothing can answer it: the user can go on.
      const left = next(change, MESSAGES.exited);
      assert.ok(ended(left) || ["ready", "refused"].includes(left.stage), JSON.stringify(change));
    }
  }
  assert.ok(seen.size > Object.keys(STAGES).length);
});

test("the result of applying may come before the answer to it, and the channel's end before either", () => {
  assert.equal(go(asking, line("applied"), line("applying")).stage, "applied");
  assert.deepEqual([go(asking, { lost: true }, line("applying")).stage, go(asking, { lost: true }, line("applying")).error.key], ["refused", "settings.error.unreachable"]);
  assert.equal(go(preparing, { lost: true }, BUILT).stage, "ready");
});

test("the value a change replaces is the one its proposal is based on", () => {
  assert.equal(go(chose, line("proposed", { from: 300 })).from, 300);
  const pointless = go(chose, line("proposed", { from: 600 }));
  assert.deepEqual([pointless.stage, pointless.error.key, pointless.id], ["refused", "settings.error.stale", 3]);
  assert.equal(next(pointless, BUILT), pointless);
});

test("the channel's denial is silent only when the user took the request back", () => {
  const denied = line("applyRefused", { error: "denied" });
  assert.equal(go(asking, denied).error.key, "settings.error.refused");
  assert.equal(go(asking, { withdraw: true }, denied).error, null);
  assert.equal(go(asking, { withdraw: true }, { lost: true }, denied).error, null);
  assert.equal(go(asking, { withdraw: true }, denied, { apply: true }, denied).error.key, "settings.error.refused");
  assert.equal(go(asking, line("applyRefused", { error: "invalid" })).error.key, "settings.error.stale");
});

test("a change that could not be thrown away is as it was, with the reason", () => {
  for (const kept of [ready, STAGES.refused]) {
    const after = go(kept, { discard: true }, line("rejectRefused", { error: "busy" }));
    assert.deepEqual([after.stage, after.error.key], [kept.stage, "settings.error.busy"]);
  }
});

test("a build that ends while its change cannot be thrown away yet can be applied, whichever is told first", () => {
  const busy = line("rejectRefused", { error: "busy" });
  for (const last of [[busy, BUILT], [BUILT, busy]]) {
    const after = go(STAGES.unheard, { discard: true }, ...last);
    assert.deepEqual([after.stage, after.closure, after.packages], ["ready", "/nix/store/system", 2]);
  }
});

const VALUES = { idle_lock: 1800, auto_login: "bob", apps_theme: null, font: "x", weather_place: { ...PLACE, latitude: 1 } };

/** Every patch ely-settings-bridge can write for alice, with the option and its value: whole below the object that is there already, the ones missing with it. */
function* bridged() {
  for (const option of OPTIONS) {
    for (const to of option.id === "weather_place" ? [PLACE, null] : choices(option.id, "alice")) {
      const names = ["ely", ...option.path];
      for (let there = 0; there < names.length; there++) {
        const value = names.slice(there + 1).reduceRight((held, name) => ({ [name]: held }), to);
        const pointer = (count) => names.slice(0, count).map((name) => `/${name}`).join("");
        const patch = [{ op: "add", path: pointer(there + 1), value }];
        if (there < names.length - 1) patch.unshift({ op: "test", path: pointer(there), value: { other: [1, { a: null }] } });
        yield { option, to, patch };
      }
    }
  }
}

/** Copies of a JSON value that each differ from it in one place: a value replaced, a key or an element gone or added. */
function* altered(value) {
  for (const other of [null, "", "/", 601, 0.123, true, [], {}, "bob"]) yield other;
  if (value === null || typeof value !== "object") return;
  if (Array.isArray(value)) yield [...value].reverse();
  for (const key of Object.keys(value)) {
    const without = structuredClone(value);
    if (Array.isArray(value)) without.splice(Number(key), 1);
    else delete without[key];
    yield without;
    for (const inner of altered(value[key])) yield Object.assign(structuredClone(value), { [key]: inner });
  }
  yield Array.isArray(value) ? [...value, { op: "remove", path: "/ely/packages" }] : { ...value, lock: 1 };
}

test("a proposal found open is the change its patch makes, which can be thrown away or built after all", () => {
  for (const { option, to, patch } of bridged()) {
    const values = { ...VALUES, [option.id]: same(VALUES[option.id], to) ? 300 : VALUES[option.id] };
    const change = adopted({ id: 7, patch }, values, "alice");
    assert.deepEqual([change.option, change.from, change.to, change.id, change.stage, change.error], [option.id, values[option.id], to, 7, "refused", null]);
    assert.equal(go(change, { discard: true }).stage, "discarding");
    assert.equal(go(change, line("built", { id: 7, closure: "/nix/store/x", packages: 1 })).stage, "ready");
    // As the channel gives it back, its keys in another order.
    const sorted = patch.map((operation) => Object.fromEntries(Object.entries(operation).reverse()));
    assert.deepEqual(adopted({ id: 7, patch: sorted }, values, "alice"), change);
  }
});

test("a proposal found open is only taken for a change when it is a patch the bridge writes", () => {
  const known = [...bridged()];
  const canonical = (value) => {
    if (value === null || typeof value !== "object") return value;
    if (Array.isArray(value)) return value.map(canonical);
    // Any place can be found, its coordinates to 2 decimals.
    if (Object.keys(value).sort().join() === "latitude,longitude,name" && [value.latitude, value.longitude].every((degrees) => Number.isFinite(degrees) && Number(degrees.toFixed(2)) === degrees) && typeof value.name === "string" && value.name.trim() !== "") return "a place";
    return Object.entries(value).sort().map(([key, held]) => [key, canonical(held)]);
  };
  // What the tested object holds is free, as long as it lacks what is added to it.
  const shape = (patch) => JSON.stringify(canonical(patch.length === 2 ? [{ ...patch[0], value: 0 }, patch[1]] : patch));
  const shapes = new Set(known.map(({ patch }) => shape(patch)));
  let taken = 0;
  let refused = 0;
  for (const { patch } of known) {
    for (const other of altered(patch)) {
      if (!Array.isArray(other) || !other.every((operation) => operation !== null && typeof operation === "object" && !Array.isArray(operation))) continue;
      const change = adopted({ id: 7, patch: other }, VALUES, "alice");
      if (change === null) {
        refused++;
        continue;
      }
      taken++;
      assert.ok(shapes.has(shape(other)), JSON.stringify(other));
      if (other.length === 2) assert.ok(!(other[1].path.split("/").pop() in other[0].value) && !Array.isArray(other[0].value), JSON.stringify(other));
    }
  }
  assert.ok(taken > 50 && refused > 1000, `${taken} ${refused}`);
});

test("a proposal found open that changes nothing any more is as one that is proposed so", () => {
  const change = adopted({ id: 3, patch: [{ op: "add", path: "/ely/desktop/lock/idleSeconds", value: 600 }] }, { ...VALUES, idle_lock: 600 }, "alice");
  assert.deepEqual(change, go(chosen("idle_lock", 600, 600), line("proposed", { from: 600 })));
});

test("a proposal that changes more than its summary would say is not taken for a change", () => {
  const values = { idle_lock: 300, auto_login: "alice", apps_theme: true, font: null, weather_place: null };
  const idle = (value) => ({ op: "add", path: "/ely/desktop/lock/idleSeconds", value });
  const lock = (value) => ({ op: "add", path: "/ely/desktop/lock", value });
  const desktop = (value) => ({ op: "test", path: "/ely/desktop", value });
  assert.equal(adopted({ id: 7, patch: [desktop({ font: null }), lock({ idleSeconds: 600 })] }, values, "alice").to, 600);
  for (const patch of [
    [idle(600), idle(1800)],
    [idle(600), { op: "add", path: "/ely/packages", value: ["blender"] }],
    [{ op: "add", path: "/ely/packages", value: ["blender"] }, idle(600)],
    [desktop({}), idle(600), { op: "remove", path: "/ely/packages" }],
    [desktop({}), lock({ idleSeconds: 600, enable: false })],
    [desktop({}), lock({ enable: false, idleSeconds: 600 })],
    // Without the test of what is there, or with what it replaces there.
    [lock({ idleSeconds: 600 })],
    [desktop({ lock: { enable: false } }), lock({ idleSeconds: 600 })],
    [{ op: "test", path: "/ely", value: {} }, lock({ idleSeconds: 600 })],
    [{ op: "replace", path: "/ely/desktop/lock/idleSeconds", value: 600 }],
    // The settings replaced as a whole.
    [{ op: "test", path: "", value: { ely: { packages: ["blender"] } } }, { op: "add", path: "", value: { ely: { desktop: { lock: { idleSeconds: 600 } } } } }],
    [{ op: "add", path: "", value: { ely: { desktop: { lock: { idleSeconds: 600 } } } } }],
    // Values the settings do not offer.
    [idle(601)],
    [{ op: "add", path: "/ely/desktop/autoLogin/user", value: "bob" }],
    [{ op: "add", path: "/ely/desktop/font", value: "Comic Sans" }],
    [{ op: "add", path: "/ely/desktop/appsTheme/enable", value: 1 }],
    ...[{ ...PLACE, zone: "x" }, { latitude: 1, longitude: 2 }, { ...PLACE, longitude: "2" }, { ...PLACE, latitude: 31.23456 }, { ...PLACE, longitude: 121.476 }, { ...PLACE, name: " " }, [], "上海"].map((value) => [{ op: "add", path: "/ely/desktop/weather/location", value }]),
    // A test of what is no object, or has what is added already.
    ...[null, [], "lock", { lock: null }].map((value) => [desktop(value), lock({ idleSeconds: 600 })]),
    [],
    [{ op: "add", path: "/ely/packages", value: ["blender"] }],
    [{ op: "add", path: "/ely/desktop/font2", value: 1 }],
    [{ op: "add", path: "/ely/desktop", value: {} }],
  ]) assert.equal(adopted({ id: 7, patch }, values, "alice"), null, JSON.stringify(patch));
});

test("a build is told of once, whether the change could not be thrown away before or after", () => {
  const told = (change, ...messages) => {
    const all = [];
    for (const message of messages) {
      const after = next(change, message);
      const key = news(change, after);
      if (key !== null) all.push(key);
      change = after;
    }
    return all;
  };
  const busy = line("rejectRefused", { error: "busy" });
  for (const last of [[BUILT, busy], [busy, BUILT], [BUILT, { exited: true }]]) assert.deepEqual(told(STAGES.unheard, { discard: true }, ...last), ["settings.notify.ready"]);
  assert.deepEqual(told(ready, { discard: true }, busy, { apply: true }, line("applyRefused", { error: "denied" }), { apply: true }, line("applying"), line("applied")), ["settings.notify.applied"]);
  assert.deepEqual(told(preparing, line("failed")), ["settings.notify.failed"]);
});

test("a failure tells whether the change was being prepared or applied", () => {
  assert.equal(go(STAGES["discarding unheard"], BUILT, line("failed")).error.key, "settings.error.apply_failed");
  assert.equal(STAGES.failed.error.key, "settings.error.prepare_failed");
  assert.equal(go(STAGES.applying, line("failed")).error.key, "settings.error.apply_failed");
});

test("every error has a text that takes its values", () => {
  for (const change of Object.values(STAGES)) {
    for (const message of Object.values(MESSAGES)) {
      const error = next(change, message)?.error;
      if (error) for (const name of variables(error.key)) assert.ok(name in error.values, `${error.key} lacks ${name}`);
    }
  }
});
