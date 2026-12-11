// The sidebar's and its popout's edge motion (shell/modules/bar/motion.mjs) against design.md 1.8's reference motion (tools/lib/reference.mjs): checked here because verify's node-test runs tools/lib/*.test.mjs.
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { test } from "node:test";
import { drawerAt, edgeAt, neckAt, springAt } from "../../shell/modules/bar/motion.mjs";
import { predictMotion, springMotion, tokenMotion } from "./reference.mjs";

const tokens = JSON.parse(readFileSync(new URL("../../design/tokens.json", import.meta.url), "utf8"));
const motion = tokens.motion;
const rebound = { nudge: motion.distance.nudge, ms: motion.duration.fast, curve: motion.curve.decelerate };

test("growing follows drawerIn from where the edge is and rests at the end", () => {
  const reference = tokenMotion({ curve: motion.curve.drawerIn, ms: motion.duration.drawerIn });
  for (let t = 0; t <= motion.duration.drawerIn + 50; t += 0.5) {
    const at = edgeAt({ from: 10, to: 60, curve: motion.curve.drawerIn, ms: motion.duration.drawerIn }, t);
    assert.ok(Math.abs(at.edge - (10 + 50 * reference(t, 50))) < 1e-6, `${t} ms: ${at.edge}`);
    assert.equal(at.done, t >= motion.duration.drawerIn);
  }
});

test("shrinking follows drawerOut, goes nudge px past the end and back, and rests there", () => {
  const reference = tokenMotion({ curve: motion.curve.drawerOut, ms: motion.duration.drawerOut, rebound: { nudgePx: rebound.nudge, ms: rebound.ms, curve: rebound.curve } });
  const end = motion.duration.drawerOut + rebound.ms;
  for (let t = 0; t <= end + 50; t += 0.5) {
    const at = edgeAt({ from: 60, to: 10, curve: motion.curve.drawerOut, ms: motion.duration.drawerOut, rebound }, t);
    assert.ok(Math.abs(at.edge - (60 - 50 * reference(t, 50))) < 1e-6, `${t} ms: ${at.edge}`);
    assert.equal(at.done, t >= end);
  }
  assert.ok(Math.abs(edgeAt({ from: 60, to: 10, curve: motion.curve.drawerOut, ms: motion.duration.drawerOut, rebound }, motion.duration.drawerOut + rebound.ms / 2).edge - (10 - rebound.nudge)) < 1e-6);
});

// D22 review round 2: moving between items, the popout's emphasized overshoot carried its right edge 14 px past a 1920 px screen; each edge now stops at its bound.
test("the popout's edges stay in their bounds and half the smaller width apart through a move, and follow edgeAt away from the bounds", () => {
  const ms = motion.duration.base;
  const curve = motion.curve.emphasized;
  let seed = 1;
  const random = () => {
    seed = (seed * 1103515245 + 12345) % 2147483648;
    return seed / 2147483648;
  };
  for (let i = 0; i < 2000; i++) {
    const width = 640 + Math.floor(random() * 3200);
    const bounds = { left: 60, right: width - 60, reach: 300 + Math.floor(random() * 1500) };
    const side = () => {
      const a = bounds.left + random() * (bounds.right - bounds.left);
      const b = bounds.left + random() * (bounds.right - bounds.left);
      return [Math.min(a, b), Math.max(a, b)];
    };
    const [l0, r0] = side();
    const [l1, r1] = side();
    const [h0, h1] = [random() * bounds.reach, random() * bounds.reach];
    const paths = { reach: { from: h0, to: h1, curve, ms }, left: { from: l0, to: l1, curve, ms }, right: { from: r0, to: r1, curve, ms } };
    for (let t = 0; t <= ms + 20; t += 2) {
      const { edges, done } = drawerAt(paths, t, bounds);
      const least = Math.min(r0 - l0, r1 - l1) / 2;
      assert.ok(edges.left >= bounds.left && edges.right <= bounds.right && edges.right - edges.left >= least - 1e-9 && edges.reach <= bounds.reach, `case ${i} at ${t} ms: ${JSON.stringify(edges)}`);
      const room = { reach: [-Infinity, bounds.reach], left: [bounds.left, bounds.right - least], right: [edges.left + least, bounds.right] };
      for (const name of ["reach", "left", "right"]) {
        const free = edgeAt(paths[name], t).edge;
        if (free >= room[name][0] && free <= room[name][1]) assert.equal(edges[name], free, `case ${i} ${name} at ${t} ms`);
      }
      assert.equal(done, t >= ms);
    }
  }
  const bounds = { left: 60, right: 1860, reach: 700 };
  const right = { from: 1500, to: 1860, curve, ms };
  const peak = Math.max(...Array.from({ length: ms + 1 }, (_, t) => edgeAt(right, t).edge));
  assert.ok(peak > bounds.right + 10, `unbounded peak ${peak}`);
  for (let t = 0; t <= ms; t++) assert.ok(drawerAt({ reach: { from: 200, to: 200, curve, ms }, left: { from: 1300, to: 1460, curve, ms }, right }, t, bounds).edges.right <= bounds.right);
});

// The opening and closing paths carry only the bottom edge.
test("an opening popout's bottom edge stops at its bound and its closing rebound passes zero", () => {
  const bounds = { left: 60, right: 1860, reach: 400 };
  const open = { reach: { from: 0, to: 400, curve: motion.curve.popout, ms: motion.duration.popout } };
  for (let t = 0; t <= motion.duration.popout; t++) assert.ok(drawerAt(open, t, bounds).edges.reach <= 400);
  const close = { reach: { from: 400, to: 0, curve: motion.curve.drawerOut, ms: motion.duration.drawerOut, rebound } };
  assert.equal(drawerAt(close, motion.duration.drawerOut + rebound.ms / 2, bounds).edges.reach, -rebound.nudge);
  assert.deepEqual(Object.keys(drawerAt(close, 0, bounds).edges), ["reach"]);
});

// design.md 1.8 rule 6 ② for the sidebar and its popout (D20, D23): their edges as BarWindow.qml (edgeAt) and Popout.qml (drawerAt, a 1080 px screen's bounds) move them, in whole pixels on 0.01 ms frames, have the token's t50, crossing and settle, alternatives included.
test("the sidebar's and the popout's edges have the tokens' rule 6 moments", () => {
  const corner = tokens.size.frame.thickness + 2 * tokens.radius.frame;
  const bounds = { left: corner, right: 1920 - corner, reach: 1080 - tokens.size.bar.height - corner };
  for (const [token, from, to, withRebound, popout] of [["drawerIn", 10, 60, false, false], ["drawerOut", 60, 10, true, false], ["popout", 0, 432, false, true], ["drawerOut", 432, 0, true, true]]) {
    const path = { from, to, curve: motion.curve[token], ms: motion.duration[token], rebound: withRebound ? rebound : undefined };
    const travel = Math.abs(to - from);
    const edge = (t) => ((popout ? drawerAt({ reach: path }, t, bounds).edges.reach : edgeAt(path, t).edge) - from) / (to - from);
    const reference = tokenMotion({ curve: path.curve, ms: path.ms, rebound: withRebound ? { nudgePx: rebound.nudge, ms: rebound.ms, curve: rebound.curve } : undefined });
    assert.deepEqual(predictMotion(edge, travel), predictMotion(reference, travel), `${token} ${from} → ${to}`);
  }
});

const spring = motion.spring;
const seeded = (seed) => () => {
  seed = (seed * 1103515245 + 12345) % 2147483648;
  return seed / 2147483648;
};
const omega = Math.sqrt(spring.stiffness);

// Liquid motion (design.md 1.8, D22 (5)): a retarget hands the edge and its velocity to a new path, so both must start where the path says; the end is a whole pixel, so resting there never changes the drawn pixel.
test("a spring path starts at its edge and velocity, moves continuously inside its envelope, and rests at its end without a pixel jump", () => {
  const random = seeded(7);
  for (let i = 0; i < 300; i++) {
    const path = { from: random() * 1400 - 200, to: Math.round(random() * 1400 - 200), velocity: random() * 6000 - 3000, spring };
    const c1 = path.from - path.to;
    const decay = spring.dampingRatio * omega;
    const envelope = Math.hypot(c1, (path.velocity + decay * c1) / (omega * Math.sqrt(1 - spring.dampingRatio ** 2)));
    assert.equal(springAt(path, 0).edge, path.from);
    assert.ok(Math.abs(springAt(path, 0).velocity - path.velocity) < 1e-6, `case ${i}`);
    let last = springAt(path, 0);
    for (let t = 0.1; t <= 2000; t += 0.1) {
      const at = springAt(path, t);
      if (at.done && !last.done) assert.ok(Math.round(last.edge) === path.to, `case ${i} at ${t} ms: ${last.edge}`);
      const bound = (at.done ? 0.01 : 0) + 2 * omega * envelope * 0.0001 + 1e-9;
      assert.ok(Math.abs(at.edge - last.edge) <= bound, `case ${i} at ${t} ms: ${last.edge} → ${at.edge}`);
      assert.ok(Math.abs(at.edge - path.to) <= envelope * Math.exp((-decay * t) / 1000) + 1e-9, `case ${i} at ${t} ms`);
      if (!springAt(path, t + 0.001).done) {
        const slope = (springAt(path, t + 0.001).edge - springAt(path, t - 0.001).edge) / 0.000002;
        assert.ok(Math.abs(slope - at.velocity) <= 1e-3 * (1 + Math.abs(at.velocity)) + 1e-3 * omega * envelope, `case ${i} at ${t} ms: ${slope} vs ${at.velocity}`);
      }
      last = at;
    }
    assert.ok(last.done && last.edge === path.to, `case ${i}`);
  }
});

test("from rest the spring's largest overshoot is the token's first overshoot", () => {
  const peakOver = springMotion(spring).peakOver;
  for (const [from, to] of [[0, 40], [0, 432], [432, 0], [200, 1100], [900, 120]]) {
    const path = { from, to, spring };
    let over = 0;
    for (let t = 0; t <= 2000; t += 0.01) over = Math.max(over, (springAt(path, t).edge - to) * Math.sign(to - from));
    assert.ok(Math.abs(over - peakOver * Math.abs(to - from)) < 1e-6 * Math.abs(to - from), `${from} → ${to}: ${over}`);
  }
});

// A closing surface goes into the bar: it ends where it first reaches the bar, before any swing back would show a sliver of it.
test("a closing spring path ends the first time it reaches its end and never passes it", () => {
  const random = seeded(11);
  for (let i = 0; i < 300; i++) {
    const path = { from: 1 + random() * 1000, to: 0, velocity: random() * 8000 - 4000, spring, closing: true };
    let t = 0;
    let at = springAt(path, 0);
    while (!at.done) {
      assert.ok(at.edge > 0, `case ${i} at ${t} ms: ${at.edge}`);
      t += 0.01;
      const next = springAt(path, t);
      if (next.done) assert.ok(at.edge <= Math.abs(at.velocity) * 0.00001 + 1e-6, `case ${i} ends at ${t} ms from ${at.edge}`);
      at = next;
    }
    assert.ok(t < 2000 && at.edge === 0, `case ${i}`);
  }
});

// The surface's outline as Popout.qml draws it, the bar's edge at y 0 and the surface below it, arcs as 12 points each.
const outline = ({ left, right, reach, neck }) => {
  const { inner: i, outer: o } = neckAt({ reach, span: right - left, neck }, tokens.radius.frame);
  const arc = (cx, cy, r, f) => Array.from({ length: 13 }, (_, k) => f((k / 12) * (Math.PI / 2))).map(([x, y]) => [cx + r * x, cy + r * y]);
  const points = [
    ...arc(left - i, i, i, (a) => [Math.sin(a), -Math.cos(a)]),
    ...arc(left + o, reach - o, o, (a) => [-Math.cos(a), Math.sin(a)]),
    ...arc(right - o, reach - o, o, (a) => [Math.sin(a), Math.cos(a)]),
    ...arc(right + i, i, i, (a) => [-Math.cos(a), -Math.sin(a)])
  ];
  return points.filter((p, k) => k === 0 || Math.hypot(p[0] - points[k - 1][0], p[1] - points[k - 1][1]) > 1e-9);
};
const crossing = (a, b, c, d) => {
  const side = (p, q, r) => Math.sign((q[0] - p[0]) * (r[1] - p[1]) - (q[1] - p[1]) * (r[0] - p[0]));
  return side(a, b, c) * side(a, b, d) < 0 && side(c, d, a) * side(c, d, b) < 0;
};
// Simple: no two segments cross, and no segment runs back along the next one or along a parallel side of the outline.
const simple = (points) => {
  const n = points.length;
  for (let i = 0; i < n; i++) {
    const [a, b, c] = [points[i], points[(i + 1) % n], points[(i + 2) % n]];
    if (Math.abs((b[0] - a[0]) * (c[1] - b[1]) - (b[1] - a[1]) * (c[0] - b[0])) < 1e-9 && (b[0] - a[0]) * (c[0] - b[0]) + (b[1] - a[1]) * (c[1] - b[1]) < 0) return false;
    for (let j = i + 2; j < n; j++) if ((j + 1) % n !== i && crossing(a, b, points[j], points[(j + 1) % n])) return false;
  }
  const xs = points.map(([x]) => x);
  return new Set(xs.filter((x, k) => x === xs[(k + 1) % n])).size === xs.filter((x, k) => x === xs[(k + 1) % n]).length;
};

test("the neck is its spring's share of the frame radius, and open and at rest it is the static drawer's corners", () => {
  const radius = tokens.radius.frame;
  const random = seeded(3);
  for (let i = 0; i < 500; i++) {
    const span = 1 + random() * 900;
    const reach = 1 + random() * 900;
    assert.deepEqual(neckAt({ reach, span, neck: 1 }, radius), { inner: Math.min(radius, reach / 2), outer: Math.min(radius, reach / 2, span / 2) });
    assert.deepEqual(neckAt({ reach: -5, span, neck: 1 }, radius), { inner: 0, outer: 0 });
    let last = neckAt({ reach, span, neck: -0.1 }, radius);
    assert.equal(last.inner, 0);
    for (let neck = -0.1; neck <= 1.1; neck += 0.01) {
      const next = neckAt({ reach, span, neck }, radius);
      assert.ok(next.inner >= last.inner && next.inner - last.inner <= radius * 0.01 + 1e-9 && next.inner + next.outer <= reach + 1e-9 && 2 * next.outer <= span + 1e-9, `case ${i} at ${neck}`);
      last = next;
    }
  }
});

// Each segment starts every path from the drawn edge at the moment the last one is cut, with its velocity where no bound held it, as Popout.qml will on a retarget.
const segments = (bounds, stages) => {
  const states = [];
  let paths = null;
  let since = 0;
  for (const { reach, left, right, cut } of stages) {
    const drawn = paths && drawerAt(paths, since, bounds);
    const from = (name, fallback) => (paths ? { edge: drawn.edges[name], velocity: drawn.velocities[name] } : { edge: fallback, velocity: 0 });
    const closing = reach === 0;
    const next = {};
    for (const [name, to, fallback] of [["reach", reach, 0], ["neck", closing ? 0 : 1, 0], ["left", left, left], ["right", right, right]]) {
      const at = from(name, fallback);
      next[name] = { from: at.edge, to, velocity: at.velocity, spring, closing: closing && (name === "reach" || name === "neck") };
    }
    paths = next;
    for (since = 0; since <= cut; since += 0.5) {
      const at = drawerAt(paths, since, bounds);
      states.push(at.edges);
      if (at.done) break;
    }
  }
  return states;
};

test("through opening, moving, interrupted and closing segments the outline is a simple closed shape and the neck moves continuously", () => {
  const radius = tokens.radius.frame;
  const corner = tokens.size.frame.thickness + 2 * radius;
  const bounds = { left: corner, right: 1920 - corner, reach: 1080 - tokens.size.bar.height - corner };
  const random = seeded(5);
  const cases = [[{ reach: 81, left: 500, right: 1140, cut: Infinity }, { reach: 81, left: 800, right: 840, cut: Infinity }, { reach: 0, left: 800, right: 840, cut: Infinity }]];
  for (let i = 0; i < 60; i++) {
    const stage = (reach) => {
      const width = Math.round(40 + random() * 600);
      const left = Math.round(bounds.left + random() * (bounds.right - bounds.left - width));
      return { reach, left, right: left + width, cut: random() < 0.5 ? random() * 300 : Infinity };
    };
    cases.push([stage(Math.round(20 + random() * 800)), stage(Math.round(20 + random() * 800)), stage(0), stage(Math.round(20 + random() * 800)), stage(0)].map((s, k, all) => (k === all.length - 1 ? { ...s, cut: Infinity } : s)));
  }
  for (const [i, stages] of cases.entries()) {
    let last = null;
    for (const edges of segments(bounds, stages)) {
      const shape = neckAt({ reach: edges.reach, span: edges.right - edges.left, neck: edges.neck }, radius);
      if (edges.reach > 0) assert.ok(simple(outline({ ...edges })), `case ${i}: ${JSON.stringify(edges)}`);
      if (last) assert.ok(Math.abs(shape.inner - last.inner) <= 2 && Math.abs(shape.outer - last.outer) <= 2, `case ${i}: ${JSON.stringify(last)} → ${JSON.stringify(shape)} at ${JSON.stringify(edges)}`);
      last = shape;
    }
    assert.deepEqual(last, { inner: 0, outer: 0 }, `case ${i}`);
  }
});

// design.md 1.8 rule 6 for the liquid motion: the edges as drawerAt moves them, in whole pixels on 0.01 ms frames, have the spring token's moments, held at the range where it stops them (review round 2: on a 640 × 400 screen an opening to the 300 px range has no overshoot), and they rest only after the token's settle.
test("spring edges have the spring token's rule 6 moments, held at their range", () => {
  const corner = tokens.size.frame.thickness + 2 * tokens.radius.frame;
  const screen = (width, height) => ({ left: corner, right: width - corner, reach: height - tokens.size.bar.height - corner });
  const [large, small] = [screen(1920, 1080), screen(640, 400)];
  assert.equal(small.reach, 300);
  for (const [from, to, closing, bounds] of [[0, 432, false, large], [0, 120, false, large], [432, 0, true, large], [200, 330, false, large], [330, 200, false, large], [0, 300, false, small], [0, 299, false, small], [0, 290, false, small], [0, 250, false, small], [0, 200, false, small]]) {
    const path = { from, to, spring, closing };
    const edge = (t) => (drawerAt({ reach: path }, t, bounds).edges.reach - from) / (to - from);
    const predicted = predictMotion(springMotion(spring, { closing, roomPx: to > from ? bounds.reach - to : Infinity }), Math.abs(to - from));
    assert.deepEqual(predictMotion(edge, Math.abs(to - from)), predicted, `${from} → ${to}`);
    let end = 0;
    while (!springAt(path, end).done) end += 0.01;
    assert.ok(end >= predicted.settle, `${from} → ${to}: done at ${end} ms, settle ${predicted.settle} ms`);
  }
});

// Review round 2: a spring whose end is not a whole pixel (100.497 → 100.503 px) rested at once and moved the drawn pixel; such ends and ranges are outside the functions' domain and throw.
test("a spring end or a range that is not a whole pixel throws, and an edge held at its range has no velocity", () => {
  assert.throws(() => springAt({ from: 100.497, to: 100.503, velocity: 0.01, spring }, 0), /not a whole pixel/);
  assert.throws(() => drawerAt({ reach: { from: 0, to: 200, spring } }, 0, { left: 60, right: 1860, reach: 300.5 }), /not a whole pixel/);
  const bounds = { left: 60, right: 1860, reach: 300 };
  const path = { from: 0, to: 290, spring };
  let held = 0;
  for (let t = 0; t <= 600; t += 0.5) {
    const at = drawerAt({ reach: path }, t, bounds);
    const free = springAt(path, t);
    if (free.edge > bounds.reach) {
      held++;
      assert.deepEqual([at.edges.reach, at.velocities.reach], [bounds.reach, 0], `at ${t} ms`);
    } else assert.deepEqual([at.edges.reach, at.velocities.reach], [free.edge, free.velocity], `at ${t} ms`);
  }
  assert.ok(held > 0);
});
