// The options the launcher's settings change (shell/modules/launcher/settings.mjs) against the ones the NixOS modules declare and the texts there are, and how a change goes on with the bridge's lines.
import assert from "node:assert/strict";
import { readdirSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { test } from "node:test";
import { adopted, choices, chosen, drafted, ended, labelKey, news, next, OPTIONS, refusalKey, same, summary, tellable, tellings, valueText } from "../../shell/modules/launcher/settings.mjs";
import { fill as filled } from "../../shell/modules/bar/format.mjs";

const root = join(import.meta.dirname, "../..");
const strings = JSON.parse(readFileSync(join(root, "shell/strings/zh_CN.json"), "utf8"));
const desktop = join(root, "modules/nixos/ely-desktop");
const modules = readdirSync(desktop)
  .filter((name) => name.endsWith(".nix"))
  .map((name) => readFileSync(join(desktop, name), "utf8"))
  .join("\n");

const PLACE = { latitude: 31.22, longitude: 121.46, name: "上海" };

/** The text with this key and values, as the launcher makes it. */
const fill = (key, values) => filled(strings[key], values);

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

test("the idle time is told in minutes, and in seconds when they are no whole minutes", () => {
  assert.deepEqual(valueText("idle_lock", 120), { key: "settings.idle_lock.minutes", values: { minutes: 2 } });
  assert.deepEqual(valueText("idle_lock", 90), { key: "settings.idle_lock.seconds", values: { seconds: 90 } });
  assert.deepEqual(variables("settings.idle_lock.seconds"), ["seconds"]);
});

test("a login of any user is on, and told by the users' names when another replaces it", () => {
  assert.equal(valueText("auto_login", "bob").key, "settings.value.on");
  assert.equal(valueText("auto_login", null).key, "settings.value.off");
  assert.deepEqual([valueText("auto_login", "bob", "alice"), valueText("auto_login", "alice", "bob")], [{ text: "bob" }, { text: "alice" }]);
  assert.equal(valueText("auto_login", "bob", null).key, "settings.value.on");
});

test("a drafted change is told by two texts that differ", () => {
  const texts = { idle_lock: [null, 1, 59, 60, 61, 90, 120, 600], auto_login: [null, "alice", "bob"], apps_theme: [true, false], font: choices("font", "alice") };
  for (const [id, held] of Object.entries(texts)) {
    const names = ["ely", ...OPTIONS.find((option) => option.id === id).path];
    for (const from of held) {
      for (const to of held) {
        const draft = drafted(JSON.stringify([{ op: "add", path: `/${names.join("/")}`, value: to }]), "", { ...VALUES, [id]: from }, "alice", fill);
        if (draft.error !== undefined) assert.ok(same(from, to) || to === "bob", `${id}: ${from} to ${to}`);
        else assert.notDeepEqual(valueText(id, from, to), valueText(id, to, from), `${id}: ${from} to ${to}`);
      }
    }
  }
});

test("the longest idle time told is the longest the option takes", () => {
  const most = Number(/idleSeconds = lib[\s\S]*?seconds <= (\d+)/.exec(modules)[1]);
  const draft = (value) => drafted(`[{"op":"add","path":"/ely/desktop/lock/idleSeconds","value":${value}}]`, "", VALUES, "alice", fill);
  assert.equal(draft(most).to, most);
  for (const value of [most + 1, 2592000, "9007199254740993", "1e300"]) assert.deepEqual(draft(value), { error: "settings.ai.error.failed" }, String(value));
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
    const change = adopted({ id: 7, patch }, values, "alice", fill);
    assert.deepEqual([change.option, change.from, change.to, change.id, change.stage, change.error], [option.id, values[option.id], to, 7, "refused", null]);
    assert.equal(go(change, { discard: true }).stage, "discarding");
    assert.equal(go(change, line("built", { id: 7, closure: "/nix/store/x", packages: 1 })).stage, "ready");
    // As the channel gives it back, its keys in another order.
    const sorted = patch.map((operation) => Object.fromEntries(Object.entries(operation).reverse()));
    assert.deepEqual(adopted({ id: 7, patch: sorted }, values, "alice", fill), change);
  }
});

test("a proposal found open is only taken for a change when it is a patch the bridge writes", () => {
  const known = [...bridged()];
  const canonical = (value) => {
    // A sentence may name any whole number of seconds.
    if (Number.isInteger(value) && value > 0) return "seconds";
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
      const change = adopted({ id: 7, patch: other }, VALUES, "alice", fill);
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
  const change = adopted({ id: 3, patch: [{ op: "add", path: "/ely/desktop/lock/idleSeconds", value: 600 }] }, { ...VALUES, idle_lock: 600 }, "alice", fill);
  assert.deepEqual(change, go(chosen("idle_lock", 600, 600), line("proposed", { from: 600 })));
});

test("a proposal that changes more than its summary would say is not taken for a change", () => {
  const values = { idle_lock: 300, auto_login: "alice", apps_theme: true, font: null, weather_place: null };
  const idle = (value) => ({ op: "add", path: "/ely/desktop/lock/idleSeconds", value });
  const lock = (value) => ({ op: "add", path: "/ely/desktop/lock", value });
  const desktop = (value) => ({ op: "test", path: "/ely/desktop", value });
  assert.equal(adopted({ id: 7, patch: [desktop({ font: null }), lock({ idleSeconds: 600 })] }, values, "alice", fill).to, 600);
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
    ...[0, -60, 1.5, "600", true].map((value) => [idle(value)]),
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
  ]) assert.equal(adopted({ id: 7, patch }, values, "alice", fill), null, JSON.stringify(patch));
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

/** The patch elyd writes to make the programs `to` when it has read `settings` (pkgs/elyd/src/settings_draft.rs, guard). */
function drawn(settings, to) {
  if (settings.ely === undefined) return [{ op: "test", path: "", value: settings }, { op: "add", path: "/ely", value: { packages: to } }];
  const path = settings.ely.packages === undefined ? "/ely" : "/ely/packages";
  return [{ op: "test", path, value: path === "/ely" ? settings.ely : settings.ely.packages }, { op: "add", path: "/ely/packages", value: to }];
}

test("a sentence's change of the programs tells what it installs or removes, drafted or found open", () => {
  for (const [settings, to, key, names] of [
    [{}, ["blender"], "settings.packages.install", ["blender"]],
    [{ ely: { desktop: { font: null } } }, ["blender", "gimp"], "settings.packages.install", ["blender", "gimp"]],
    [{ ely: { packages: ["vlc"] } }, ["vlc", "blender"], "settings.packages.install", ["blender"]],
    [{ ely: { packages: ["vlc", "gimp", "krita"] } }, ["gimp"], "settings.packages.remove", ["vlc", "krita"]],
  ]) {
    const patch = drawn(settings, to);
    const draft = drafted(JSON.stringify(patch), "", VALUES, "alice", fill);
    assert.deepEqual(draft, { patch: JSON.stringify(patch), option: "packages", from: settings.ely?.packages ?? [], to });
    assert.deepEqual(tellings(draft, fill), names.map((name) => fill(key, { names: name })));
    assert.deepEqual(variables(key), ["names"]);
    const change = adopted({ id: 7, patch }, VALUES, "alice", fill);
    assert.deepEqual([change.option, change.from, change.to, change.stage], ["packages", draft.from, to, "refused"]);
  }
  assert.deepEqual(variables(labelKey("packages")), []);
});

test("a patch of the programs that does more than is told is no change", () => {
  const add = (value) => ({ op: "add", path: "/ely/packages", value });
  const read = (value) => ({ op: "test", path: "/ely/packages", value });
  for (const patch of [
    // Installs and removes, reorders, changes nothing, or names no programs.
    [read(["vlc"]), add(["gimp"])],
    [read(["vlc", "gimp"]), add(["gimp", "vlc"])],
    [read(["vlc"]), add(["blender", "vlc"])],
    [read(["vlc"]), add(["vlc"])],
    [read([]), add([])],
    [read(["vlc"]), add(["vlc", 1])],
    [read(["vlc"]), add(["vlc", ""])],
    [read("vlc"), add(["vlc", "gimp"])],
    // No names nixpkgs has, or longer than a row shows whole.
    [read([]), add(["blender now"])],
    [read([]), add(["a\nb"])],
    [read(["vlc", "软件"]), add(["vlc"])],
    [read([]), add(["blender", "W".repeat(94)])],
    [read(["W".repeat(94), "vlc"]), add(["vlc"])],
    [read(["vlc"]), add("gimp")],
    // Without the test of the list as it was read, or with another.
    [add(["blender"])],
    [{ op: "test", path: "/ely", value: { packages: ["vlc"] } }, add(["blender"])],
    [{ op: "test", path: "", value: {} }, add(["blender"])],
    [{ op: "test", path: "/ely/desktop", value: {} }, add(["blender"])],
    [{ op: "test", path: "/ely", value: [] }, add(["blender"])],
    // With something else.
    [read(["vlc"]), { op: "add", path: "/ely/desktop/font", value: null }, add(["vlc", "gimp"])],
    [read(["vlc"]), add(["vlc", "gimp"]), { op: "remove", path: "/ely/desktop" }],
    [{ op: "test", path: "", value: {} }, { op: "add", path: "/ely", value: { packages: ["blender"], storage: {} } }],
    [{ op: "test", path: "", value: { ely: {} } }, { op: "add", path: "/ely", value: { packages: ["blender"] } }],
  ]) {
    assert.equal(adopted({ id: 7, patch }, VALUES, "alice", fill), null, JSON.stringify(patch));
    assert.deepEqual(drafted(JSON.stringify(patch), "", VALUES, "alice", fill), { error: "settings.ai.error.failed" }, JSON.stringify(patch));
  }
});

test("a sentence comes to the change its patch makes, or to why there is none", () => {
  const patch = JSON.stringify([{ op: "add", path: "/ely/desktop/lock/idleSeconds", value: 90 }]);
  assert.deepEqual(drafted(patch, "", { ...VALUES, idle_lock: 300 }, "alice", fill), { patch, option: "idle_lock", from: 300, to: 90 });
  // The system has it so by the option's default, which the settings elyd reads do not say.
  assert.deepEqual(drafted(patch, "", { ...VALUES, idle_lock: 90 }, "alice", fill), { error: "settings.ai.error.same" });
  for (const [error, key] of Object.entries({ NotFound: "not_found", Invalid: "same", Failed: "failed", Denied: "failed", unavailable: "failed" })) {
    assert.deepEqual(drafted("", error, VALUES, "alice", fill), { error: `settings.ai.error.${key}` });
    assert.deepEqual(variables(`settings.ai.error.${key}`), []);
  }
});

test("the settings can tell every option elyd may change by a sentence", () => {
  const source = readFileSync(join(root, "pkgs/elyd/src/settings_draft.rs"), "utf8");
  const paths = [...source.matchAll(/^const [A-Z_]+: &str = "([a-zA-Z.]+)";$/gm)].map((match) => match[1]);
  assert.equal(paths.length, 4);
  for (const path of paths) assert.ok(OPTIONS.some((option) => option.path.join(".") === path), path);
});

test("what a change does is told whole on the narrowest screen, or it is no change", () => {
  const tokens = JSON.parse(readFileSync(join(root, "design/tokens.json"), "utf8"));
  // Launcher.qml's span on a screen 640 px wide, without its margins and ResultRow.qml's, with what settings.mjs allows each character.
  const corner = tokens.size.frame.thickness + 2 * tokens.radius.frame;
  const width = Math.min(tokens.size.launcher.width, 640 - 2 * corner) - 2 * tokens.space.lg - 2 * tokens.space.md;
  const most = 3 * Math.floor(width / 14.5);
  assert.equal(tokens.font.size.md, 14);
  const name = (length) => "W".repeat(length - fill("settings.packages.install", { names: "" }).length);
  const place = (length) => ({ ...PLACE, name: "地".repeat(length) });
  const weather = (value) => [{ op: "add", path: "/ely/desktop/weather/location", value }];
  const none = { ...VALUES, weather_place: null };
  const around = tellings({ option: "weather_place", from: null, to: place(0) }, fill)[0].length;
  for (const [patch, longer] of [
    [drawn({}, [name(most)]), drawn({}, [name(most + 1)])],
    [weather(place(most - around)), weather(place(most - around + 1))],
  ]) {
    const draft = drafted(JSON.stringify(patch), "", none, "alice", fill);
    assert.deepEqual(tellings(draft, fill).map((text) => text.length), [most]);
    assert.notEqual(adopted({ id: 7, patch }, none, "alice", fill), null);
    assert.deepEqual(drafted(JSON.stringify(longer), "", none, "alice", fill), { error: "settings.ai.error.failed" });
    assert.equal(adopted({ id: 7, patch: longer }, none, "alice", fill), null);
  }
  for (const hidden of ["\n", "\u0007", "\u202e", "\u2028"]) assert.equal(adopted({ id: 7, patch: weather({ ...PLACE, name: `上${hidden}海` }) }, none, "alice", fill), null);
});

test("every character that breaks a line or is not seen makes a text no telling, and the ones in use do not", () => {
  const told = (name) => tellable({ option: "weather_place", from: null, to: { ...PLACE, name } }, fill);
  for (let point = 0; point < 0x110000; point++) {
    if (point >= 0xd800 && point < 0xe000) continue;
    const character = String.fromCodePoint(point);
    if (/[\p{Cc}\p{Cf}\p{Zl}\p{Zp}]/u.test(character)) assert.ok(!told(character), point.toString(16));
    else if (/[\p{L}\p{M}\p{P}\p{Zs}]/u.test(character)) assert.ok(told(character), point.toString(16));
  }
});

test("a place the settings offer is one a shell that starts anew finds again", () => {
  for (const [from, to] of [[null, PLACE], [PLACE, { ...PLACE, latitude: 29.33 }], [{ ...PLACE, name: "地".repeat(60) }, { ...PLACE, name: "地".repeat(40) }], [null, { ...PLACE, name: "地".repeat(110) }]]) {
    const patch = [{ op: "add", path: "/ely/desktop/weather/location", value: to }];
    assert.equal(adopted({ id: 7, patch }, { ...VALUES, weather_place: from }, "alice", fill) !== null, tellable({ option: "weather_place", from, to }, fill));
  }
});

test("a long name among the programs that stay keeps no other from being installed", () => {
  const long = "W".repeat(300);
  const draft = drafted(JSON.stringify(drawn({ ely: { packages: [long, "vlc"] } }, [long, "vlc", "blender"])), "", VALUES, "alice", fill);
  assert.deepEqual(tellings(draft, fill), [fill("settings.packages.install", { names: "blender" })]);
});

test("the names of programs are the ones ely.packages takes", () => {
  const module = readFileSync(join(root, "modules/nixos/ely-config/default.nix"), "utf8");
  const source = readFileSync(join(root, "shell/modules/launcher/settings.mjs"), "utf8");
  const [, taken] = /strMatching "((?:[^"\\]|\\.)*)"/.exec(module);
  assert.equal(/const NAME = \/\^(.*)\$\/;/.exec(source)[1], JSON.parse(`"${taken}"`));
});

test("a change of several programs is one text in the settings' list and one for each where it is confirmed", () => {
  const change = { option: "packages", from: ["vlc"], to: ["vlc", "blender", "gimp"] };
  const installs = (names) => fill("settings.packages.install", { names });
  assert.equal(summary(change, fill), installs("blender、gimp"));
  assert.deepEqual(tellings(change, fill), [installs("blender"), installs("gimp")]);
});
