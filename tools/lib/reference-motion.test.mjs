import assert from "node:assert/strict";
import { test } from "node:test";
import { allowedSettles, CARD, CARD_CLOSE, CLOSE, judgeMotion, motionMeasures, OPEN, POPOUT, predictMotion, sampleEdge, tokenMotion } from "./reference.mjs";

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

// T32: the lock card logs its frames from the start of its motion to the first frame at its end, so the log rests where it ends.
test("a frame log that ends where its motion stopped is judged whole with rests: the lock card opening and closing, 349 px every 16 ms", () => {
  const open = tokenMotion(TOKENS[3]), close = tokenMotion({ curve: TOKENS[1].curve, ms: TOKENS[1].ms });
  const opening = sampleEdge(open, 349, 16, 0).filter((f) => f.ms >= 0 && f.ms <= 416);
  const closing = sampleEdge(close, 349, 16, 0).filter((f) => f.ms >= 0 && f.ms <= 224);
  assert.deepEqual(judgeMotion(Array(5).fill(opening), { ...CARD, peakOver: open.peakOver, predicted: predictMotion(open, 349), rests: true }), { failures: [], excluded: 0 });
  const options = { ...CARD_CLOSE, peakOver: close.peakOver, predicted: predictMotion(close, 349) };
  assert.throws(() => judgeMotion(Array(5).fill(closing), options), /only 0 of 5 recordings are usable/);
  assert.deepEqual(judgeMotion(Array(5).fill(closing), { ...options, rests: true }), { failures: [], excluded: 0 });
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

test("the earlier settle needs a possible start that every frame misses the excursion from: drawerIn 81 px at 0, 16, …, 192 ms then every 4 ms, with the 248, 252 and 256 ms frames cut to 1 px, fails", () => {
  const token = TOKENS[0], motion = tokenMotion(token), times = [];
  for (let ms = -16; ms <= 192; ms += 16) times.push(ms);
  for (let ms = 196; ms <= 1500; ms += 4) times.push(ms);
  const frames = times.map((ms) => ({ ms, edge: Math.round(motion(ms, 81) * 81) }));
  assert.deepEqual([248, 252, 256].map((ms) => frames.find((f) => f.ms === ms).edge), [83, 83, 83]);
  const cut = frames.map((f) => ([248, 252, 256].includes(f.ms) ? { ms: f.ms, edge: 82 } : f));
  assert.deepEqual(judgeMotion([frames, frames, frames, frames, frames], rule(token, 81)), { failures: [], excluded: 0 });
  assert.ok(judgeMotion([cut, cut, cut, cut, cut], rule(token, 81)).failures.includes("token settle"));
});

// Deterministic generator (mulberry32) so a failing case can be replayed from its seed.
const random = (seed) => () => {
  seed = (seed + 0x6d2b79f5) | 0;
  let t = Math.imul(seed ^ (seed >>> 15), 1 | seed);
  t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
  return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
};
const jitteredFrames = (motion, travel, next) => {
  const frames = [];
  for (let ms = -Number((4 + next() * 16).toFixed(1)); ms <= 1500; ms = Number((ms + 4 + next() * 16).toFixed(1))) frames.push({ ms, edge: Math.round(motion(ms, travel) * travel) });
  return frames;
};

for (const token of TOKENS) {
  test(`${token.name} as its token passes rule 6 with every frame interval anywhere in 4–20 ms and any phase`, () => {
    const failed = [];
    for (const travel of token.travels) for (let seed = 1; seed <= 40; seed++) {
      const next = random(seed * 1000 + travel), recordings = Array.from({ length: 5 }, () => jitteredFrames(tokenMotion(token), travel, next));
      const r = judgeMotion(recordings, rule(token, travel));
      if (r.failures.length) failed.push(`${travel} px, seed ${seed}: ${r.failures.join(", ")}`);
    }
    assert.deepEqual(failed, []);
  });
}

for (const [token, travel] of [[TOKENS[0], 81], [TOKENS[3], 89]]) {
  test(`${token.name} ${travel} px with frame intervals anywhere in 4–20 ms and the frames inside its short excursion cut to within 1 px of the end: with no start that misses it the recording fails, else a token recording from the earliest such start passes the same way`, () => {
    const motion = tokenMotion(token), p = predicted(token, travel), alternative = p.alternatives[0].settle, wrong = [], kinds = { caught: 0, avoidable: 0 };
    const trueStart = sampleEdge(motion, travel, 0.01, 0).find((f) => f.edge > 5).ms, [a, b] = p.alternatives[0].excursions[0];
    for (let seed = 1; seed <= 200; seed++) {
      const frames = jitteredFrames(motion, travel, random(seed));
      const inside = frames.filter((f) => f.ms >= trueStart + a && f.ms <= trueStart + b && Math.abs(f.edge - travel) > 1);
      if (!inside.length) continue;
      const cut = frames.map((f) => (inside.includes(f) ? { ms: f.ms, edge: travel + Math.sign(f.edge - travel) } : f));
      const m = motionMeasures(cut, { thresholdPx: 5 });
      let start = null;
      for (let e = Math.round(m.startBefore * 100) + 1; e <= Math.round(m.start * 100) && start === null; e++) if (!cut.some((f) => f.ms >= e / 100 + a && f.ms <= e / 100 + b)) start = e / 100;
      if (start === null) {
        kinds.caught++;
        if (!judgeMotion([cut, cut, cut, cut, cut], rule(token, travel)).failures.includes("token settle")) wrong.push(`seed ${seed}: no start misses the excursion, yet it passes`);
        continue;
      }
      kinds.avoidable++;
      const shifted = cut.map((f) => ({ ms: f.ms, edge: Math.round(motion(f.ms - (start - trueStart), travel) * travel) })), s = motionMeasures(shifted, { thresholdPx: 5 });
      if (s.start !== m.start || s.startBefore !== m.startBefore) wrong.push(`seed ${seed}, start ${start}: another timing start`);
      if (shifted.some((f) => f.ms >= start + a && f.ms <= start + b && Math.abs(f.edge - travel) > 1)) wrong.push(`seed ${seed}, start ${start}: the excursion is seen`);
      if (judgeMotion([shifted, shifted, shifted, shifted, shifted], rule(token, travel)).failures.length) wrong.push(`seed ${seed}, start ${start}: the token recording fails`);
      if (!allowedSettles(shifted, s, p).includes(alternative)) wrong.push(`seed ${seed}, start ${start}: the earlier settle is not allowed`);
    }
    assert.deepEqual(wrong, []);
    assert.ok(kinds.caught > 0 && kinds.avoidable > 0, JSON.stringify(kinds));
  });
}

test("a token's prediction is the recording's measure on frames 0.01 ms apart", () => {
  const p = predictMotion(tokenMotion({ curve: [0.33, 1, 0.68, 1], ms: 200 }), 100);
  assert.ok(p.t50 > 0 && p.t50 < p.cross && p.cross <= 200);
  assert.ok(p.settle < p.cross);
});
