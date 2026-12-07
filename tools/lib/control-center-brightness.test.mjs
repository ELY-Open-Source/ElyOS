// The control center's brightness write queue (shell/modules/control-center/brightness.mjs): checked here because verify's node-test runs tools/lib/*.test.mjs.
import assert from "node:assert/strict";
import { test } from "node:test";
import { idle, levelOf, request, settle } from "../../shell/modules/control-center/brightness.mjs";

const backlight = (generation, device, maximum) => ({ generation, device, maximum });
const panelA = backlight(1, "panel-a", 100);

test("a write asked for while none runs starts at once, at its level on the backlight in use", () => {
  assert.deepEqual(request(idle, panelA, 40), {
    queue: { running: { generation: 1, device: "panel-a", level: 40 }, waiting: null },
    start: { generation: 1, device: "panel-a", level: 40 },
  });
});

test("a level stays within 0 and the backlight's maximum", () => {
  for (const maximum of [1, 7, 10, 255, 937]) {
    for (let percent = -10; percent <= 110; percent++) {
      const level = levelOf(percent, backlight(1, "panel", maximum));
      assert.ok(Number.isInteger(level) && level >= 0 && level <= maximum, `${percent}% of ${maximum}: ${level}`);
    }
  }
});

test("writes asked for while one runs wait; only the latest is kept", () => {
  let { queue } = request(idle, panelA, 40);
  for (const percent of [50, 60, 70]) {
    const asked = request(queue, panelA, percent);
    assert.equal(asked.start, null);
    queue = asked.queue;
  }
  assert.deepEqual(settle(queue, panelA, true).start, { generation: 1, device: "panel-a", level: 70 });
});

test("a waiting write equal to the call that ran is not sent again", () => {
  const { queue } = request(request(idle, panelA, 40).queue, panelA, 40);
  assert.deepEqual(settle(queue, panelA, true), { queue: idle, start: null });
});

test("a write waiting from before a device change is dropped, also when the new backlight has the old one's name", () => {
  // panel-a (maximum 100) is set to 80% during a drag; the device list changes before the running call ends.
  const { queue } = request(request(idle, panelA, 50).queue, panelA, 80);
  for (const now of [backlight(2, "panel-b", 10), backlight(2, "panel-a", 10), backlight(2, "panel-a", 100), backlight(3, "panel-a", 100)])
    assert.deepEqual(settle(queue, now, true), { queue: idle, start: null }, JSON.stringify(now));
});

test("while the new backlight's maximum is not read yet there is no backlight: writes are refused and a waiting one is dropped", () => {
  assert.throws(() => request(idle, null, 80), /no backlight/);
  const { queue } = request(request(idle, panelA, 50).queue, panelA, 80);
  assert.deepEqual(settle(queue, null, true), { queue: idle, start: null });
});

test("a waiting write gets its level from the backlight in use when its call starts", () => {
  const { queue } = request(request(idle, panelA, 50).queue, panelA, 80);
  assert.deepEqual(settle(queue, backlight(1, "panel-a", 10), true).start, { generation: 1, device: "panel-a", level: 8 });
});

test("a call that could not start ends the queue: the waiting write is dropped", () => {
  const { queue } = request(request(idle, panelA, 50).queue, panelA, 80);
  assert.deepEqual(settle(queue, panelA, false), { queue: idle, start: null });
});

test("settling with nothing running is an error", () => {
  assert.throws(() => settle(idle, panelA, true), /nothing running/);
});

test("over any sequence of writes, device changes, same-name replacements, maximums read and call ends, a call belongs to the generation in use, stays within its maximum, runs one at a time, and the latest write still owed is sent last", () => {
  let seed = 7;
  const random = (n) => {
    seed = (seed * 1103515245 + 12345) % 2147483648;
    return Math.floor(seed / 65536) % n;
  };
  const names = ["panel-a", "panel-b"];
  const maximums = [10, 100, 255];
  for (let run = 0; run < 1000; run++) {
    let generation = 1;
    let device = names[random(2)];
    let maximum = maximums[random(3)];
    // null until the maximum of the current generation's device is read.
    let inUse = backlight(generation, device, maximum);
    let queue = idle;
    // The latest write asked for, until a call that could not start or a change of the device list drops it.
    let owed = null;
    let lastSent = null;
    const check = (started) => {
      if (started === null) return;
      assert.ok(inUse !== null, JSON.stringify({ run, started }));
      assert.equal(started.generation, inUse.generation, JSON.stringify({ run, started, inUse }));
      assert.equal(started.device, inUse.device, JSON.stringify({ run, started, inUse }));
      assert.ok(started.level >= 0 && started.level <= inUse.maximum, JSON.stringify({ run, started, inUse }));
      assert.deepEqual(queue.running, started);
      lastSent = started;
    };
    for (let stepIndex = 0; stepIndex < 60; stepIndex++) {
      const action = random(6);
      if (action === 0 && inUse !== null) {
        owed = { generation: inUse.generation, percent: random(121) - 10 };
        const asked = request(queue, inUse, owed.percent);
        queue = asked.queue;
        check(asked.start);
      } else if (action === 1 || action === 2) {
        // Another device, or the same name replaced: either way a new generation without a known maximum.
        generation++;
        device = action === 1 ? names[random(2)] : device;
        maximum = maximums[random(3)];
        inUse = null;
        owed = null;
      } else if (action === 3) {
        inUse = backlight(generation, device, maximum);
      } else if (queue.running !== null) {
        const started = action === 4;
        const settled = settle(queue, inUse, started);
        queue = settled.queue;
        if (!started) owed = null;
        check(settled.start);
        // A call started from the queue is the latest write asked for in this generation.
        if (settled.start !== null) assert.ok(owed !== null && owed.generation === settled.start.generation && settled.start.level === levelOf(owed.percent, inUse), JSON.stringify({ run, owed, started: settled.start }));
      }
      assert.ok(queue.waiting === null || queue.running !== null, JSON.stringify(queue));
    }
    while (queue.running !== null) {
      const settled = settle(queue, inUse, true);
      queue = settled.queue;
      check(settled.start);
    }
    if (owed !== null && inUse !== null && owed.generation === inUse.generation) {
      assert.equal(lastSent.generation, owed.generation, JSON.stringify({ run, owed, lastSent }));
      assert.equal(lastSent.level, levelOf(owed.percent, inUse), JSON.stringify({ run, owed, lastSent, inUse }));
    }
  }
});
