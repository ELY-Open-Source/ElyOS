// The OSD's backlight reads (shell/modules/osd/backlight.mjs) under random requests and read ends: checked here because verify's node-test runs tools/lib/*.test.mjs.
import assert from "node:assert/strict";
import { test } from "node:test";
import * as Backlight from "../../shell/modules/osd/backlight.mjs";

function random(seed) {
  let value = seed >>> 0;
  return (bound) => {
    value = (Math.imul(value, 1664525) + 1013904223) >>> 0;
    return (value >>> 16) % bound;
  };
}

test("at most one read runs, and once reads stop the last one started after the last request", () => {
  for (let seed = 1; seed <= 500; seed++) {
    const pick = random(seed);
    let state = Backlight.initial();
    let running = false;
    let lastRequest = -1;
    let lastStart = -1;
    for (let step = 0; step < 100; step++) {
      let result;
      if (pick(2) === 0) {
        lastRequest = step;
        result = Backlight.request(state);
      } else if (running) {
        running = false;
        result = Backlight.finished(state);
      } else {
        continue;
      }
      state = result.state;
      if (result.start) {
        assert.ok(!running, `seed ${seed} step ${step}: a read started while one runs`);
        running = true;
        lastStart = step;
      }
      assert.equal(state.running, running, `seed ${seed} step ${step}`);
      if (!running) assert.ok(lastStart >= lastRequest, `seed ${seed} step ${step}: the request of step ${lastRequest} was dropped, the last read started at step ${lastStart}`);
    }
  }
});

test("requests during a read start one more read when it ends, however many came", () => {
  let result = Backlight.request(Backlight.initial());
  assert.ok(result.start);
  for (let i = 0; i < 3; i++) {
    result = Backlight.request(result.state);
    assert.equal(result.start, false);
  }
  result = Backlight.finished(result.state);
  assert.ok(result.start);
  result = Backlight.finished(result.state);
  assert.equal(result.start, false);
  assert.deepEqual(result.state, Backlight.initial());
});
