import assert from "node:assert/strict";
import { test } from "node:test";
import { judgeMotion, motionMeasures, predictMotion, sampleEdge, tokenMotion } from "./reference.mjs";

// Comparison ranges of design.md 1.8 rule 6 (raw caelestia end points).
const OPEN = { t50: [0, 123.3], cross: [128.5, 279.8], settle: [89.1, 561.8], overRatio: [0.0093, 0.0306] };
const CLOSE = { t50: [0, 140.8], cross: [144.6, 326.6], settle: [124.9, 531.7], overPx: [0, 6] };
const POPOUT = { t50: [0, 75.9], cross: [49.2, 155.6], settle: [294.5, 417.2], overRatio: [0.0371, 0.0394] };
const CARD = { t50: [48.2, 65.5], cross: [173.7, 263.3], settle: [368.5, 477.9], overRatio: [0.0168, 0.0182] };
const REBOUND = { nudgePx: 4, ms: 120, curve: [0.33, 1, 0.68, 1] };
const TOKENS = [
  { name: "drawerIn", curve: [0.23, 1.31, 0.36, 0.97], ms: 483, ranges: OPEN, travels: [51, 81, 82, 103, 403, 430, 547, 557] },
  { name: "drawerOut", curve: [0.45, 0.32, 0.56, 0.92], ms: 221, rebound: REBOUND, ranges: CLOSE, travels: [51, 82, 103, 403, 430, 547, 557] },
  { name: "popout", curve: [0, 1.01, 0, 1.12], ms: 309, ranges: POPOUT, travels: [431] },
  { name: "cardExpand", curve: [0.28, 1.01, 0.19, 1.06], ms: 403, ranges: CARD, travels: [34, 89, 349] },
];
const INTERVALS = [8, 11, 16.7, 20], SLOW_INTERVALS = [33, 40];
const phases = (interval) => Array.from({ length: 10 }, (_, k) => (k * interval) / 10);
const fiveOf = (motion, travel, interval, phase) => Array.from({ length: 5 }, () => sampleEdge(motion, travel, interval, phase));
const predictions = new Map();
const predicted = (token, travel) => {
  const key = `${token.name} ${travel}`;
  if (!predictions.has(key)) predictions.set(key, predictMotion(tokenMotion(token), travel));
  return predictions.get(key);
};
const rule = (token, travel) => ({ ...token.ranges, peakOver: tokenMotion(token).peakOver, predicted: predicted(token, travel) });
const judge = (token, motion, travel, interval, phase) => judgeMotion(fiveOf(motion, travel, interval, phase), rule(token, travel));
const UNUSABLE = /only 0 of 5 recordings are usable, rule 6 needs 5/;

test("a token's motion is its bezier over its duration, the rebound after it and nothing past that", () => {
  const m = tokenMotion({ curve: [0.33, 1, 0.68, 1], ms: 200 });
  assert.equal(m(0), 0);
  assert.equal(m(200), 1);
  assert.equal(m(1000), 1);
  assert.ok(m(100) > 0.5 && m(100) < 1);
  const out = tokenMotion({ curve: [0.45, 0.32, 0.56, 0.92], ms: 221, rebound: REBOUND });
  assert.ok(Math.abs(out(221 + 60, 100) * 100 - 104) < 1e-9);
  assert.equal(out(221 + 120, 100), 1);
  assert.ok(Math.abs(tokenMotion({ curve: [0.28, 1.01, 0.19, 1.06], ms: 403 }).peakOver - 0.0169) < 0.0001);
});

test("sampling puts one frame before the motion and then one every interval from the phase, in whole pixels", () => {
  const frames = sampleEdge((t) => Math.min(1, Math.max(0, t / 100)), 50, 20, 18, 160);
  assert.deepEqual(frames.slice(0, 3), [{ ms: -2, edge: 0 }, { ms: 18, edge: 9 }, { ms: 38, edge: 19 }]);
  assert.ok(frames.every((f) => Number.isInteger(f.edge)));
});

test("each moment is the interval its two frames allow: from the frame before the event less the start frame, to the event frame less the frame before the start", () => {
  const frames = [0, 0, 10, 30, 60, 100, 105, 100, 100].map((edge, i) => ({ ms: i * 20, edge }));
  const m = motionMeasures(frames, { thresholdPx: 5 });
  assert.equal(m.travel, 100);
  assert.deepEqual(m.t50, [20, 60]);
  assert.deepEqual(m.cross, [40, 80]);
  assert.deepEqual(m.settle, [80, 120]);
  assert.equal(m.overPx, 5);
  assert.equal(m.between, 3);
});

test("the reviewer's case passes: cardExpand at 349 px sampled every 20 ms with phase 18 ms", () => {
  const card = TOKENS[3];
  const result = judge(card, tokenMotion(card), 349, 20, 18);
  assert.deepEqual(result.failures, []);
});

for (const token of TOKENS) {
  test(`${token.name} as its token passes rule 6 at every travel, frame interval and phase`, () => {
    const motion = tokenMotion(token), failed = [];
    for (const travel of token.travels) for (const interval of INTERVALS) for (const phase of phases(interval)) {
      const r = judge(token, motion, travel, interval, phase);
      if (r.failures.length) failed.push(`${travel} px, ${interval} ms, phase ${phase.toFixed(2)}: ${r.failures.join(", ")}`);
    }
    assert.deepEqual(failed, []);
  });

  test(`${token.name} at 1.5 times and 0.5 times its duration fails rule 6 at every travel, frame interval and phase`, () => {
    const passed = [];
    for (const factor of [1.5, 0.5]) {
      const motion = tokenMotion({ ...token, ms: token.ms * factor });
      for (const travel of token.travels) for (const interval of INTERVALS) for (const phase of phases(interval)) {
        if (!judge(token, motion, travel, interval, phase).failures.length) passed.push(`× ${factor}, ${travel} px, ${interval} ms, phase ${phase.toFixed(2)}`);
      }
    }
    assert.deepEqual(passed, []);
  });
}

test("a jump fails rule 6: 10 px, then at 160 ms past the end, back on it at 480 ms", () => {
  const jump = (t) => (t <= 0 ? 0 : t < 160 ? 0.02 : t < 480 ? 1.02 : 1);
  const token = TOKENS[0];
  for (const interval of INTERVALS) for (const phase of phases(interval)) {
    const r = judge(token, jump, 500, interval, phase);
    assert.ok(r.failures.includes("between"), `${interval} ms, phase ${phase}: ${r.failures}`);
  }
});

for (const token of TOKENS) {
  test(`${token.name} recorded at more than 20 ms a frame is set aside, and five such recordings cannot be judged`, () => {
    for (const interval of SLOW_INTERVALS) for (const phase of phases(interval)) {
      assert.throws(() => judge(token, tokenMotion(token), token.travels[0], interval, phase), UNUSABLE);
    }
  });
}

test("the reviewer's dropped frame sets the recording aside: drawerIn, 82 px, every 16 ms, without the 256 ms frame", () => {
  const token = TOKENS[0], good = sampleEdge(tokenMotion(token), 82, 16, 0), dropped = good.filter((f) => f.ms !== 256);
  assert.equal(good.find((f) => f.ms === 256).edge, 84);
  assert.throws(() => judgeMotion([dropped, dropped, dropped, dropped, dropped], rule(token, 82)), UNUSABLE);
  assert.deepEqual(judgeMotion([good, good, good, good, good, dropped], rule(token, 82)), { failures: [], excluded: 1 });
});

for (const token of TOKENS) {
  test(`${token.name} as its token recorded every 16 ms with any one frame missing either passes or is set aside, never fails`, () => {
    const failed = [];
    for (const travel of token.travels) for (const phase of phases(16)) {
      const frames = sampleEdge(tokenMotion(token), travel, 16, phase);
      for (let i = 1; i < frames.length - 1; i++) {
        const dropped = frames.filter((_, j) => j !== i);
        try {
          const r = judgeMotion([dropped, dropped, dropped, dropped, dropped], rule(token, travel));
          if (r.failures.length) failed.push(`${travel} px, phase ${phase}, without ${frames[i].ms} ms: ${r.failures.join(", ")}`);
        } catch (e) {
          if (!UNUSABLE.test(e.message)) failed.push(`${travel} px, phase ${phase}, without ${frames[i].ms} ms: ${e.message}`);
        }
      }
    }
    assert.deepEqual(failed, []);
  });
}

test("a recording that ends before the token's settle plus 20 ms is set aside", () => {
  const token = TOKENS[0], good = sampleEdge(tokenMotion(token), 403, 16, 0), short = good.filter((f) => f.ms <= 300);
  assert.deepEqual(judgeMotion([good, good, good, good, good, short], rule(token, 403)), { failures: [], excluded: 1 });
});

test("the reviewer's slow recording is set aside before anything is measured on it", () => {
  const token = TOKENS[0], good = sampleEdge(tokenMotion(token), 82, 16, 0), slow = [0, 40, 80].map((ms) => ({ ms, edge: 0 }));
  assert.deepEqual(judgeMotion([good, good, good, good, good, slow], rule(token, 82)), { failures: [], excluded: 1 });
});

test("the reviewer's overshoot fails: each recording's ratio on its own travel, 0.5 px each way, then the medians", () => {
  const token = TOKENS[2], motion = tokenMotion(token);
  const recordings = [[415, 17], [416, 17], [419, 17], [420, 18], [425, 16]].map(([travel, over]) => {
    const frames = sampleEdge(motion, travel, 8, 0), peak = Math.max(...frames.map((f) => f.edge)) - travel;
    return frames.map((f) => ({ ms: f.ms, edge: f.edge > travel ? travel + Math.round(((f.edge - travel) * over) / peak) : f.edge }));
  });
  assert.deepEqual(recordings.map((frames) => motionMeasures(frames, { thresholdPx: 5 }).overPx), [17, 17, 17, 18, 16]);
  assert.deepEqual(judgeMotion(recordings, rule(token, 419)).failures, ["over"]);
});

test("a moment whose token prediction lies outside caelestia's range is checked against the token only: cardExpand at 89 px every 8 ms", () => {
  const card = TOKENS[3], p = predicted(card, 89);
  assert.ok(p.settle < CARD.settle[0]);
  assert.deepEqual(judge(card, tokenMotion(card), 89, 8, 0).failures, []);
  assert.ok(judge(card, tokenMotion({ ...card, ms: card.ms * 1.5 }), 89, 8, 0).failures.length > 0);
});

test("the earlier settle is allowed only to a recording that could have missed the short excursion: drawerIn 81 px every 4 ms with the 248, 252 and 256 ms frames cut to 1 px fails", () => {
  const token = TOKENS[0], frames = sampleEdge(tokenMotion(token), 81, 4, 0);
  const at = (ms) => frames.find((f) => f.ms === ms);
  assert.deepEqual([248, 252, 256].map((ms) => at(ms).edge), [83, 83, 83]);
  const cut = frames.map((f) => ([248, 252, 256].includes(f.ms) ? { ms: f.ms, edge: 82 } : f));
  assert.deepEqual(judgeMotion([frames, frames, frames, frames, frames], rule(token, 81)).failures, []);
  assert.ok(judgeMotion([cut, cut, cut, cut, cut], rule(token, 81)).failures.includes("token settle"));
});

const decimalFrames = (motion, travel, startMs, phaseMs, intervalMs) => {
  const frames = [{ ms: 0, edge: 0 }];
  for (let k = 0; Number((phaseMs + k * intervalMs).toFixed(1)) <= 1500; k++) {
    const ms = Number((phaseMs + k * intervalMs).toFixed(1));
    frames.push({ ms, edge: Math.round(motion(ms - startMs, travel) * travel) });
  }
  return frames;
};

test("frame intervals compare at the timestamps' precision: drawerIn 82 px at 0, 0.1, 20.1, …, 260.1 ms is usable", () => {
  const token = TOKENS[0], frames = decimalFrames(tokenMotion(token), 82, 10, 0.1, 20);
  assert.ok(frames.some((f, i) => i > 0 && f.ms - frames[i - 1].ms > 20));
  assert.deepEqual(judgeMotion([frames, frames, frames, frames, frames], rule(token, 82)).failures, []);
});

test("every token recorded every 20 ms at non-whole phases given to 0.1 ms is usable and passes; every 20.1 ms it is set aside", () => {
  const failed = [];
  for (const token of TOKENS) for (const travel of token.travels) for (const phase of [0.1, 0.3, 7.7, 13.9, 19.9]) {
    const frames = decimalFrames(tokenMotion(token), travel, 10, phase, 20);
    try {
      const r = judgeMotion([frames, frames, frames, frames, frames], rule(token, travel));
      if (r.failures.length) failed.push(`${token.name} ${travel} px, phase ${phase}: ${r.failures.join(", ")}`);
    } catch (e) {
      failed.push(`${token.name} ${travel} px, phase ${phase}: ${e.message}`);
    }
    const slow = decimalFrames(tokenMotion(token), travel, 10, phase, 20.1);
    assert.throws(() => judgeMotion([slow, slow, slow, slow, slow], rule(token, travel)), UNUSABLE);
  }
  assert.deepEqual(failed, []);
});

test("a token's prediction is the recording's measure on frames 0.01 ms apart", () => {
  const p = predictMotion(tokenMotion({ curve: [0.33, 1, 0.68, 1], ms: 200 }), 100);
  assert.ok(p.t50 > 0 && p.t50 < p.cross && p.cross <= 200);
  assert.ok(p.settle < p.cross);
});
