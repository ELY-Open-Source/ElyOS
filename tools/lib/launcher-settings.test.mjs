// The options the launcher's settings change (shell/modules/launcher/settings.mjs) against the ones the NixOS modules declare and the texts there are, and how a change goes on with the bridge's lines.
import assert from "node:assert/strict";
import { readdirSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { test } from "node:test";
import { choices, chosen, ended, next, OPTIONS, refusalKey, same, valueText } from "../../shell/modules/launcher/settings.mjs";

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
  return change.unheard ? "unheard" : change.stage;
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
  unheard: { ...PROPOSAL, built: "ready", discard: "discarding" },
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

test("a failure tells whether the change was being prepared or applied", () => {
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
