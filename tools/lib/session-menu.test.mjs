// The session menu's state machine (shell/modules/session/menu.mjs), driven by random event sequences: checked here because verify's node-test runs tools/lib/*.test.mjs.
import assert from "node:assert/strict";
import { test } from "node:test";
import * as Menu from "../../shell/modules/session/menu.mjs";

// Stand-ins for Qt's key codes and modifier flags, which the menu gets from QML.
const KEYS = { escape: 1, left: 2, right: 3, tab: 4, backtab: 5, enter: 6, returnKey: 7, space: 8 };
const MODIFIERS = { shift: 0x02000000, control: 0x04000000, alt: 0x08000000, meta: 0x10000000, keypad: 0x20000000 };
const LETTERS = [76, 79, 82, 80];
// Which actions are confirmed after their command succeeds (lock: the compositor must report the session locked).
const CONFIRMED = [true, false, false, false];
const COUNT = LETTERS.length;

function random(seed) {
  let value = seed >>> 0;
  return (bound) => {
    value = (Math.imul(value, 1664525) + 1013904223) >>> 0;
    return (value >>> 16) % bound;
  };
}

// One random run: the menu reduced over random events, with a model of the one command that may be in flight.
function simulate(seed, steps) {
  const pick = random(seed);
  let state = Menu.initial();
  // The action in flight: {action, stage}, stage "run" while its command runs, "confirm" while it is confirmed, "done" once it waits for the session to end; or null.
  let flight = null;
  const log = [];
  for (let step = 0; step < steps; step++) {
    const kind = pick(7);
    const before = state;
    if (kind === 0) {
      state = Menu.open(state);
    } else if (kind === 1) {
      state = Menu.close(state);
    } else if (kind === 2) {
      const action = pick(COUNT);
      const result = Menu.run(state, action);
      state = result.state;
      if (result.start) {
        assert.equal(flight, null, "a command started while another runs");
        assert.ok(before.open, "a command started from a closed menu");
        flight = { action, stage: "run" };
      }
      log.push({ step, kind: "run", action, start: result.start });
    } else if ((kind === 3 || kind === 4) && flight !== null && flight.stage !== "done") {
      const ok = kind === 3;
      const outcome = flight.stage === "run" ? (ok ? { began: true, code: 0, errors: "" } : [{ began: false, code: 0, errors: "" }, { began: true, code: 1, errors: "denied" }, { began: true, code: 0, errors: "qs: no target" }][pick(3)]) : null;
      let result;
      if (flight.stage === "run") {
        result = Menu.exited(state, flight.action, outcome, CONFIRMED[flight.action]);
      } else {
        result = Menu.confirmed(state, flight.action, ok ? ["true", "false"][pick(2)] : ["ended", "error"][pick(2)]);
      }
      state = result.state;
      const action = flight.action;
      const next = { confirm: "confirm", ask: "confirm", wait: "done", close: null, fail: null };
      assert.ok(result.effect in next, `unknown effect ${result.effect}`);
      flight = next[result.effect] === null ? null : { action, stage: next[result.effect] };
      log.push({ step, kind: "result", action, effect: result.effect, error: state.error });
      if (result.effect === "fail") assert.deepEqual(state.error?.action, action, "a failure is reported for another action than the one that failed");
    } else if (kind === 5 && state.error !== null) {
      state = Menu.expire(state, state.error);
    } else if (kind === 6) {
      state = Menu.expire(state, { action: pick(COUNT), detail: "stale" });
    }
    // In flight, whatever the menu did meanwhile, the action is the one the menu waits for.
    if (flight !== null) assert.equal(state.busy, flight.action, `step ${step}: busy ${state.busy} while ${flight.action} is in flight (${JSON.stringify(log.slice(-4))})`);
    else assert.equal(state.busy, -1, `step ${step}: busy ${state.busy} with nothing in flight`);
    assert.ok(Number.isInteger(state.busy) && state.busy >= -1 && state.busy < COUNT);
  }
}

test("a command in flight stays the menu's busy action across closing and reopening, and its result goes to it alone", () => {
  for (let seed = 1; seed <= 400; seed++) simulate(seed, 200);
});

test("closing and reopening while a command runs keeps it, and its failure is reported for it", () => {
  let state = Menu.open(Menu.initial());
  let result = Menu.run(state, 2);
  assert.ok(result.start);
  state = Menu.open(Menu.close(result.state));
  assert.equal(state.busy, 2);
  result = Menu.run(state, 0);
  assert.equal(result.start, false);
  result = Menu.exited(result.state, 2, { began: true, code: 1, errors: "denied" }, false);
  assert.equal(result.effect, "fail");
  assert.deepEqual(result.state.error, { action: 2, detail: "denied" });
  assert.equal(result.state.busy, -1);
});

test("a confirmed action succeeds only once the confirmation says true: false asks again, an ended or failed check is a failure", () => {
  let state = Menu.open(Menu.initial());
  state = Menu.run(state, 0).state;
  let result = Menu.exited(state, 0, { began: true, code: 0, errors: "" }, true);
  assert.equal(result.effect, "confirm");
  assert.equal(result.state.busy, 0);
  result = Menu.confirmed(result.state, 0, "false");
  assert.equal(result.effect, "ask");
  assert.equal(result.state.busy, 0);
  const done = Menu.confirmed(result.state, 0, "true");
  assert.equal(done.effect, "close");
  assert.equal(done.state.busy, -1);
  assert.equal(done.state.error, null);
  for (const answer of ["ended", "error"]) {
    const failed = Menu.confirmed(result.state, 0, answer);
    assert.equal(failed.effect, "fail");
    assert.deepEqual(failed.state.error, { action: 0, detail: "" });
  }
});

test("a command that cannot start, exits non-zero, or writes to stderr fails with its stderr as the detail", () => {
  for (const [outcome, detail] of [
    [{ began: false, code: 0, errors: "" }, ""],
    [{ began: true, code: 1, errors: "Access denied" }, "Access denied"],
    [{ began: true, code: 0, errors: "no target lock" }, "no target lock"],
  ]) {
    for (const confirm of [true, false]) {
      const state = Menu.run(Menu.open(Menu.initial()), 3).state;
      const result = Menu.exited(state, 3, outcome, confirm);
      assert.equal(result.effect, "fail");
      assert.deepEqual(result.state.error, { action: 3, detail });
    }
  }
});

test("an expired error clears only itself, not a newer one", () => {
  let state = Menu.run(Menu.open(Menu.initial()), 1).state;
  state = Menu.exited(state, 1, { began: true, code: 1, errors: "first" }, false).state;
  const first = state.error;
  state = Menu.run(state, 2).state;
  state = Menu.exited(state, 2, { began: true, code: 1, errors: "second" }, false).state;
  assert.deepEqual(Menu.expire(state, first).error, { action: 2, detail: "second" });
  assert.equal(Menu.expire(state, state.error).error, null);
});

test("L, O, R and P run their action only without Control, Alt or Meta, and never with Shift", () => {
  const masks = [0, MODIFIERS.shift, MODIFIERS.control, MODIFIERS.alt, MODIFIERS.meta, MODIFIERS.keypad];
  for (let combination = 0; combination < 1 << masks.length; combination++) {
    const modifiers = masks.reduce((sum, mask, bit) => ((combination >> bit) & 1 ? sum | mask : sum), 0);
    const plain = (modifiers & ~MODIFIERS.keypad) === 0;
    LETTERS.forEach((key, index) => {
      const command = Menu.keyCommand(key, modifiers, KEYS, MODIFIERS, LETTERS);
      assert.deepEqual(command, plain ? { type: "run", action: index } : null, `key ${key}, modifiers ${modifiers.toString(16)}`);
    });
    for (const key of [KEYS.enter, KEYS.returnKey, KEYS.space]) assert.deepEqual(Menu.keyCommand(key, modifiers, KEYS, MODIFIERS, LETTERS), plain ? { type: "activate" } : null);
  }
});

test("arrows, Tab and Shift+Tab move the focus, Esc closes, other keys do nothing", () => {
  const command = (key, modifiers = 0) => Menu.keyCommand(key, modifiers, KEYS, MODIFIERS, LETTERS);
  assert.deepEqual(command(KEYS.left), { type: "move", by: -1 });
  assert.deepEqual(command(KEYS.right), { type: "move", by: 1 });
  assert.deepEqual(command(KEYS.tab), { type: "move", by: 1 });
  assert.deepEqual(command(KEYS.backtab, MODIFIERS.shift), { type: "move", by: -1 });
  assert.deepEqual(command(KEYS.escape), { type: "close" });
  assert.deepEqual(command(KEYS.escape, MODIFIERS.control), { type: "close" });
  for (const key of [65, 81, 0x01000030]) assert.equal(command(key), null);
});
