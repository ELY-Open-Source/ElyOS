// The control center's brightness write queue (shell/modules/control-center/brightness.mjs): checked here because verify's node-test runs tools/lib/*.test.mjs.
import assert from "node:assert/strict";
import { test } from "node:test";
import { idle, request, settle } from "../../shell/modules/control-center/brightness.mjs";

const write = (device, level) => ({ device, level });

test("a write asked for while none runs starts at once", () => {
  assert.deepEqual(request(idle, write("panel-a", 4)), { queue: { running: write("panel-a", 4), waiting: null }, start: write("panel-a", 4) });
});

test("writes asked for while one runs wait; only the latest is kept", () => {
  let { queue } = request(idle, write("panel-a", 4));
  for (const level of [5, 6, 7]) {
    const asked = request(queue, write("panel-a", level));
    assert.equal(asked.start, null);
    queue = asked.queue;
  }
  assert.deepEqual(queue, { running: write("panel-a", 4), waiting: write("panel-a", 7) });
  assert.deepEqual(settle(queue, "panel-a", true), { queue: { running: write("panel-a", 7), waiting: null }, start: write("panel-a", 7) });
});

test("a waiting write equal to the one that ran is not sent again", () => {
  const { queue } = request(request(idle, write("panel-a", 4)).queue, write("panel-a", 4));
  assert.deepEqual(settle(queue, "panel-a", true), { queue: idle, start: null });
});

test("a write waiting for a backlight that is no longer the one in use is dropped", () => {
  // panel-a (maximum 100) is set to 80 during a drag, then panel-b (maximum 10) replaces it before the running call ends.
  const { queue } = request(request(idle, write("panel-a", 50)).queue, write("panel-a", 80));
  assert.deepEqual(settle(queue, "panel-b", true), { queue: idle, start: null });
  assert.deepEqual(settle(queue, "", true), { queue: idle, start: null });
});

test("a call that could not start ends the queue: the waiting write is dropped", () => {
  const { queue } = request(request(idle, write("panel-a", 50)).queue, write("panel-a", 80));
  assert.deepEqual(settle(queue, "panel-a", false), { queue: idle, start: null });
});

test("settling with nothing running is an error", () => {
  assert.throws(() => settle(idle, "panel-a", true), /nothing running/);
});

test("over any sequence of writes, device changes and call ends, a call only starts for the backlight in use, one at a time, and the latest write still owed for it is sent last", () => {
  let seed = 7;
  const random = (n) => {
    seed = (seed * 1103515245 + 12345) % 2147483648;
    return Math.floor(seed / 65536) % n;
  };
  const devices = ["panel-a", "panel-b", ""];
  for (let run = 0; run < 500; run++) {
    let queue = idle;
    let device = devices[random(2)];
    // The latest write asked for, until a call that could not start or a change of backlight drops it.
    let owed = null;
    let lastSent = null;
    const check = (started) => {
      if (started === null) return;
      assert.equal(started.device, device, JSON.stringify({ run, started, device }));
      assert.deepEqual(queue.running, started);
      lastSent = started;
    };
    for (let stepIndex = 0; stepIndex < 40; stepIndex++) {
      const action = random(4);
      if (action === 0 && device !== "") {
        owed = write(device, random(11));
        const asked = request(queue, owed);
        queue = asked.queue;
        check(asked.start);
      } else if (action === 1) {
        device = devices[random(3)];
      } else if (queue.running !== null) {
        const started = action === 2;
        const { waiting } = queue;
        const settled = settle(queue, device, started);
        if (!started || (waiting !== null && waiting.device !== device)) owed = null;
        queue = settled.queue;
        check(settled.start);
      }
      assert.ok(queue.waiting === null || queue.running !== null, JSON.stringify(queue));
    }
    while (queue.running !== null) {
      const settled = settle(queue, device, true);
      queue = settled.queue;
      check(settled.start);
    }
    if (owed !== null && owed.device === device) assert.deepEqual(lastSent, owed, JSON.stringify({ run, owed, lastSent }));
  }
});
