import assert from "node:assert/strict";
import { test } from "node:test";
import { pollUntil } from "./poll.mjs";

/** A clock that only moves when the poller waits, so the tests need no real time. */
function fakeClock() {
  let now = 0;
  return {
    now: () => now,
    delay: async (ms) => {
      now += ms;
    },
  };
}

test("returns the first truthy value and stops checking", async () => {
  const clock = fakeClock();
  const seen = [];
  const value = await pollUntil(
    () => {
      seen.push(clock.now());
      return seen.length === 3 && "ready";
    },
    { timeoutMs: 1000, intervalMs: 100, what: "x", ...clock },
  );
  assert.equal(value, "ready");
  assert.deepEqual(seen, [0, 100, 200]);
});

test("a thrown check counts as not yet; the timeout names what was awaited and the last error", async () => {
  const clock = fakeClock();
  await assert.rejects(
    pollUntil(
      () => {
        throw new Error("not up");
      },
      { timeoutMs: 300, intervalMs: 100, what: "the agent", ...clock },
    ),
    { message: "timed out after 300 ms waiting for the agent; last error: not up" },
  );
});

test("the timeout carries the last result", async () => {
  const clock = fakeClock();
  await assert.rejects(pollUntil(() => "", { timeoutMs: 50, intervalMs: 100, what: "a line", ...clock }), {
    message: 'timed out after 50 ms waiting for a line; last result: ""',
  });
});

test("an aborted signal fails at once with its reason, before or between checks", async () => {
  const clock = fakeClock();
  const before = new AbortController();
  before.abort(new Error("interrupted"));
  let checks = 0;
  await assert.rejects(pollUntil(() => ++checks && false, { timeoutMs: 1000, intervalMs: 10, what: "x", signal: before.signal, ...clock }), {
    message: "interrupted",
  });
  assert.equal(checks, 0);

  const during = new AbortController();
  await assert.rejects(
    pollUntil(
      () => {
        during.abort(new Error("the VM exited with 1"));
        return false;
      },
      { timeoutMs: 1000, intervalMs: 10, what: "x", signal: during.signal, ...clock },
    ),
    { message: "the VM exited with 1" },
  );
  assert.equal(clock.now(), 0);
});
