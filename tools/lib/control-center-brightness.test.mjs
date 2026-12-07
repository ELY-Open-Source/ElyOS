// The control center's brightness write queue (shell/modules/control-center/brightness.mjs): checked here because verify's node-test runs tools/lib/*.test.mjs.
import assert from "node:assert/strict";
import { test } from "node:test";
import { idle, request, settle } from "../../shell/modules/control-center/brightness.mjs";

test("a write asked for while none runs starts at once", () => {
  assert.deepEqual(request(idle, 40), { queue: { running: 40, waiting: null }, start: 40 });
});

test("writes asked for while one runs wait; only the latest is kept and starts when the running one ends", () => {
  let { queue } = request(idle, 40);
  for (const percent of [50, 60, 70]) {
    const asked = request(queue, percent);
    assert.equal(asked.start, null);
    queue = asked.queue;
  }
  assert.deepEqual(queue, { running: 40, waiting: 70 });
  assert.deepEqual(settle(queue, true), { queue: { running: 70, waiting: null }, start: 70 });
});

test("a waiting write equal to the one that ran still runs: the backlight may have changed under it", () => {
  const { queue } = request(request(idle, 55).queue, 55);
  assert.deepEqual(settle(queue, true), { queue: { running: 55, waiting: null }, start: 55 });
});

test("a call that could not start ends the queue: the waiting write is dropped", () => {
  const { queue } = request(request(idle, 50).queue, 80);
  assert.deepEqual(settle(queue, false), { queue: idle, start: null });
});

test("a call that ran and failed still lets the waiting write go", () => {
  const { queue } = request(request(idle, 50).queue, 80);
  assert.deepEqual(settle(queue, true).start, 80);
});

test("settling with nothing running is an error", () => {
  assert.throws(() => settle(idle, true), /nothing running/);
});

test("over any sequence of writes and call ends, one call runs at a time, each is a percent asked for, and the latest still owed is sent last", () => {
  let seed = 7;
  const random = (n) => {
    seed = (seed * 1103515245 + 12345) % 2147483648;
    return Math.floor(seed / 65536) % n;
  };
  for (let run = 0; run < 1000; run++) {
    let queue = idle;
    // The latest percent asked for, until a call that could not start drops it.
    let owed = null;
    let lastSent = null;
    // Writes asked for while a call ran and not yet followed by a call; a call that could not start drops them.
    let askedSinceStart = 0;
    const asked = new Set();
    const check = (started) => {
      if (started === null) return;
      assert.ok(asked.has(started), JSON.stringify({ run, started }));
      assert.equal(queue.running, started);
      lastSent = started;
      askedSinceStart = 0;
    };
    for (let stepIndex = 0; stepIndex < 60; stepIndex++) {
      const action = random(3);
      if (action === 0) {
        // Few distinct percents, so a waiting write often equals the running one.
        owed = random(4) * 5;
        asked.add(owed);
        const result = request(queue, owed);
        queue = result.queue;
        if (result.start === null) askedSinceStart++;
        check(result.start);
      } else if (queue.running !== null) {
        const started = action === 1;
        const settled = settle(queue, started);
        queue = settled.queue;
        if (!started) {
          owed = null;
          askedSinceStart = 0;
        }
        check(settled.start);
        // A call started from the queue is the latest write asked for.
        if (settled.start !== null) assert.equal(settled.start, owed, JSON.stringify({ run, owed, started: settled.start }));
      }
      assert.ok(queue.waiting === null || queue.running !== null, JSON.stringify(queue));
    }
    while (queue.running !== null) {
      const settled = settle(queue, true);
      queue = settled.queue;
      check(settled.start);
    }
    if (owed !== null) assert.equal(lastSent, owed, JSON.stringify({ run, owed, lastSent }));
    // Every write asked for after the last call started runs after it, equal percent or not.
    assert.equal(askedSinceStart, 0, JSON.stringify({ run, askedSinceStart }));
  }
});
