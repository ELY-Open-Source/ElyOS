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

test("at most one read runs, reads stop only after one started after the last request, and a read opens the OSD only for a showing request it answers", () => {
  for (let seed = 1; seed <= 500; seed++) {
    const pick = random(seed);
    let state = Backlight.initial();
    let running = false;
    let lastRequest = -1;
    let lastStart = -1;
    // Showing requests not yet answered by a started read, and those the running read answers.
    let waiting = false;
    let answering = false;
    for (let step = 0; step < 100; step++) {
      let result;
      if (pick(2) === 0) {
        const show = pick(2) === 0;
        lastRequest = step;
        waiting ||= show;
        result = Backlight.request(state, show);
      } else if (running) {
        running = false;
        result = Backlight.finished(state);
        assert.equal(result.show, answering, `seed ${seed} step ${step}: the ended read's show`);
        answering = false;
      } else {
        continue;
      }
      state = result.state;
      if (result.start) {
        assert.ok(!running, `seed ${seed} step ${step}: a read started while one runs`);
        running = true;
        lastStart = step;
        answering = waiting;
        waiting = false;
      }
      assert.equal(state.running !== null, running, `seed ${seed} step ${step}`);
      if (!running) assert.ok(lastStart >= lastRequest, `seed ${seed} step ${step}: the request of step ${lastRequest} was dropped, the last read started at step ${lastStart}`);
    }
  }
});

test("requests during a read start one more read when it ends, however many came", () => {
  let result = Backlight.request(Backlight.initial(), false);
  assert.ok(result.start);
  for (let i = 0; i < 3; i++) {
    result = Backlight.request(result.state, false);
    assert.equal(result.start, false);
  }
  result = Backlight.finished(result.state);
  assert.ok(result.start);
  result = Backlight.finished(result.state);
  assert.equal(result.start, false);
  assert.deepEqual(result.state, Backlight.initial());
});

test("a showing request during a quiet read opens the OSD with the queued read, not the running one", () => {
  let result = Backlight.request(Backlight.initial(), false);
  result = Backlight.request(result.state, true);
  assert.equal(result.start, false);
  result = Backlight.finished(result.state);
  assert.equal(result.show, false);
  assert.ok(result.start);
  result = Backlight.finished(result.state);
  assert.equal(result.show, true);
  assert.equal(result.start, false);
});

test("a quiet request during a showing read keeps the running read's show and queues a quiet read", () => {
  let result = Backlight.request(Backlight.initial(), true);
  result = Backlight.request(result.state, false);
  result = Backlight.finished(result.state);
  assert.equal(result.show, true);
  assert.ok(result.start);
  assert.equal(Backlight.finished(result.state).show, false);
});

test("a showing request queued before a quiet one still opens the OSD", () => {
  let result = Backlight.request(Backlight.initial(), false);
  result = Backlight.request(result.state, true);
  result = Backlight.request(result.state, false);
  result = Backlight.finished(result.state);
  assert.equal(result.show, false);
  assert.equal(Backlight.finished(result.state).show, true);
});
