// The confirmation popup's state (shell/modules/ai-panel/confirm.mjs), driven by random event sequences: checked here because verify's node-test runs tools/lib/*.test.mjs.
import assert from "node:assert/strict";
import { test } from "node:test";
import * as Confirm from "../../shell/modules/ai-panel/confirm.mjs";

function random(seed) {
  let value = seed >>> 0;
  return (below) => {
    value = (Math.imul(value, 1664525) + 1013904223) >>> 0;
    return value % below;
  };
}

test("requests show one at a time in the order asked, only the one shown takes an answer, and those past their deadline leave", () => {
  // How much the sequences exercised: the longest queue, answers sent, answers refused with a queue, and requests dropped at their deadline.
  const seen = { longest: 0, sent: 0, refusedQueued: 0, dropped: 0 };
  for (let seed = 1; seed <= 200; seed++) {
    const pick = random(seed);
    let state = Confirm.initial();
    // The model: the requests asked and still waiting, in order, with their deadlines.
    let waiting = [];
    let now = 0;
    let next = 0;
    for (let step = 0; step < 80; step++) {
      const event = pick(20);
      if (event < 8) {
        // Mostly new requests, sometimes one already waiting again.
        const again = pick(4) === 0 && waiting.length > 0;
        const request = again ? waiting[pick(waiting.length)].request : `r${next++}`;
        const deadline = now + 1000 * (5 + pick(60));
        state = Confirm.ask(state, { request, skill: "notes", kind: "beyond", permissions: [], deadline });
        if (!waiting.some((item) => item.request === request)) waiting.push({ request, deadline });
      } else if (event < 14) {
        // The request shown when the user started to answer, answered a little later; time may pass without a tick in between.
        const request = waiting[0]?.request ?? "r0";
        now += pick(4) === 0 ? 1000 * pick(20) : 0;
        const live = waiting.filter((item) => item.deadline > now);
        const sends = live.length > 0 && live[0].request === request;
        const result = Confirm.answer(state, request, now);
        assert.equal(result.send, sends, "only the request shown and not past its deadline takes an answer");
        if (result.send) {
          live.shift();
          seen.sent += 1;
        } else seen.dropped += waiting.length - live.length;
        waiting = live;
        state = result.state;
      } else if (event < 16) {
        const request = waiting.length > 1 ? waiting[1 + pick(waiting.length - 1)].request : `r${next + 1}`;
        const result = Confirm.answer(state, request, now);
        assert.equal(result.send, false, "only the request shown takes an answer");
        assert.equal(result.state, state);
        if (waiting.length > 1) seen.refusedQueued += 1;
      } else if (event < 19) {
        now += 1000 * pick(20);
        const before = waiting.length;
        waiting = waiting.filter((item) => item.deadline > now);
        seen.dropped += before - waiting.length;
        state = Confirm.due(state, now);
      } else {
        state = Confirm.lost(state);
        waiting = [];
      }
      seen.longest = Math.max(seen.longest, waiting.length);
      assert.deepEqual(
        state.queue.map((item) => item.request),
        waiting.map((item) => item.request),
      );
      assert.equal(Confirm.current(state)?.request ?? null, waiting[0]?.request ?? null);
      assert.equal(Confirm.shown(state), waiting.length > 0 || state.error !== null);
    }
  }
  assert.ok(seen.longest >= 5, `the longest queue was ${seen.longest}`);
  assert.ok(seen.sent >= 500 && seen.refusedQueued >= 100 && seen.dropped >= 100, JSON.stringify(seen));
});

test("an answer to a request past its deadline is not sent, and drops it", () => {
  let state = Confirm.ask(Confirm.initial(), { request: "a", skill: "notes", kind: "beyond", permissions: [], deadline: 63120 });
  state = Confirm.ask(state, { request: "b", skill: "notes", kind: "beyond", permissions: [], deadline: 90000 });
  const late = Confirm.answer(state, "a", 63130);
  assert.equal(late.send, false);
  assert.deepEqual(late.state.queue.map((item) => item.request), ["b"]);
  assert.equal(Confirm.answer(late.state, "a", 63130).send, false, "the request pressed on is gone, so the next one is not answered");
  assert.equal(Confirm.answer(late.state, "b", 63130).send, true);
});

test("a failed answer is shown, with or without a request after it, until its own hold ends", () => {
  let state = Confirm.ask(Confirm.initial(), { request: "a", skill: "notes", kind: "first-run", permissions: [], deadline: 60000 });
  state = Confirm.answer(state, "a", 0).state;
  assert.equal(Confirm.shown(state), false);
  state = Confirm.refused(state, "a", "NotFound");
  assert.equal(Confirm.shown(state), true);
  assert.equal(Confirm.current(state), null);
  const first = state.error;
  state = Confirm.ask(state, { request: "b", skill: "notes", kind: "beyond", permissions: [], deadline: 60000 });
  assert.equal(state.error, first, "a request after it leaves the failure shown");
  state = Confirm.refused(state, "b", "Failed");
  assert.equal(Confirm.expire(state, first), state);
  assert.equal(Confirm.expire(state, state.error).error, null);
  assert.equal(Confirm.due(state, 59999), state);
  assert.equal(Confirm.due(state, 60000).queue.length, 0);
});

test("every kind elyd lists has its string and value, and nothing else has one", () => {
  const listed = {
    "files.read:$CWD": ["confirm.permission.files_read", { path: "$CWD" }],
    "files.write:/home/me/a:b": ["confirm.permission.files_write", { path: "/home/me/a:b" }],
    "programs:git": ["confirm.permission.programs", { name: "git" }],
    network: ["confirm.permission.network", {}],
    "memory.read:terminal": ["confirm.permission.memory_read", { category: "terminal" }],
    "memory.write:documents": ["confirm.permission.memory_write", { category: "documents" }],
    "intents.read": ["confirm.permission.intents_read", {}],
    "intents.write": ["confirm.permission.intents_write", {}],
  };
  for (const [permission, [key, values]] of Object.entries(listed)) assert.deepEqual(Confirm.entry(permission), { key, values }, permission);
  for (const permission of ["network:all", "programs", "intents.read:x", "files.exec:/", "", "memory:terminal"]) assert.equal(Confirm.entry(permission), null, permission);
});
