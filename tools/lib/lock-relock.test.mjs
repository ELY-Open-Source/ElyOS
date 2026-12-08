// The shell's lock starts (shell/modules/lock/relock.mjs): checked here because verify's node-test runs tools/lib/*.test.mjs.
import assert from "node:assert/strict";
import { test } from "node:test";
import { end, request, stopped } from "../../shell/modules/lock/relock.mjs";

test("a lock asked for while none runs starts ely-lock", () => {
  assert.deepEqual(request(stopped), { state: { running: true }, start: true });
});

test("a lock asked for while ely-lock runs starts nothing", () => {
  const { state } = request(stopped);
  assert.deepEqual(request(state), { state, start: false });
});

test("an unlock while still idle locks again", () => {
  assert.deepEqual(end(request(stopped).state, true, 0, true), { state: { running: true }, start: true });
});

test("an unlock after input since the idle timeout ends there", () => {
  assert.deepEqual(end(request(stopped).state, true, 0, false), { state: stopped, start: false });
});

test("ely-lock failing or not starting never starts it again, idle or not", () => {
  const { state } = request(stopped);
  assert.deepEqual(end(state, true, 1, true), { state: stopped, start: false });
  assert.deepEqual(end(state, false, 0, true), { state: stopped, start: false });
});

test("ending with nothing running is an error", () => {
  assert.throws(() => end(stopped, true, 0, true), /no ely-lock running/);
});

test("over any sequence of input, idle timeouts, lock requests and lock ends, one ely-lock runs at a time and an idle session is left unlocked only after a failed lock", () => {
  let seed = 11;
  const random = (n) => {
    seed = (seed * 1103515245 + 12345) % 2147483648;
    return Math.floor(seed / 65536) % n;
  };
  for (let run = 0; run < 1000; run++) {
    let state = stopped;
    let idle = false;
    // Steps at which the idle timeout last fell and a lock last failed.
    let idleAt = -1;
    let failedAt = -1;
    const ask = () => {
      const asked = request(state);
      assert.equal(asked.start, !state.running);
      state = asked.state;
    };
    for (let step = 0; step < 80; step++) {
      const action = random(4);
      if (action === 0) {
        idle = false;
      } else if (action === 1 && !idle) {
        idle = true;
        idleAt = step;
        ask();
      } else if (action === 2) {
        ask();
      } else if (action === 3 && state.running) {
        const started = random(4) !== 0;
        const code = random(3) === 0 ? 1 : 0;
        const ended = end(state, started, code, idle);
        state = ended.state;
        assert.equal(state.running, ended.start);
        if (!started || code !== 0) {
          assert.equal(ended.start, false);
          failedAt = step;
        }
      }
      if (!state.running && idle) assert.ok(failedAt >= idleAt, JSON.stringify({ run, step, idleAt, failedAt }));
    }
  }
});
