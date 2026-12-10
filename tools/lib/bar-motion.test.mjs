// The sidebar's and its popout's edge motion (shell/modules/bar/motion.mjs) against design.md 1.8's reference motion (tools/lib/reference.mjs): checked here because verify's node-test runs tools/lib/*.test.mjs.
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { test } from "node:test";
import { drawerAt, edgeAt } from "../../shell/modules/bar/motion.mjs";
import { predictMotion, tokenMotion } from "./reference.mjs";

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
test("the popout's edges stay in their bounds and in order through a move, and follow edgeAt away from the bounds", () => {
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
      assert.ok(edges.left >= bounds.left && edges.right <= bounds.right && edges.left <= edges.right && edges.reach <= bounds.reach, `case ${i} at ${t} ms: ${JSON.stringify(edges)}`);
      for (const name of ["reach", "left", "right"]) {
        const free = edgeAt(paths[name], t).edge;
        if (free >= bounds.left && free <= bounds.right && free <= (name === "reach" ? bounds.reach : Infinity) && (name !== "right" || free >= edges.left))
          assert.equal(edges[name], free, `case ${i} ${name} at ${t} ms`);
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
