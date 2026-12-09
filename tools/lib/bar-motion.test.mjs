// The sidebar's and its popout's edge motion (shell/modules/bar/motion.mjs) against design.md 1.8's reference motion (tools/lib/reference.mjs): checked here because verify's node-test runs tools/lib/*.test.mjs.
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { test } from "node:test";
import { edgeAt } from "../../shell/modules/bar/motion.mjs";
import { predictMotion, tokenMotion } from "./reference.mjs";

const motion = JSON.parse(readFileSync(new URL("../../design/tokens.json", import.meta.url), "utf8")).motion;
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

// design.md 1.8 rule 6 ② for the sidebar and its popout (D20): their edges, in whole pixels on 0.01 ms frames, have the token's t50, crossing and settle, alternatives included.
test("the sidebar's and the popout's edges have the tokens' rule 6 moments", () => {
  for (const [token, from, to, withRebound] of [["drawerIn", 10, 60, false], ["drawerOut", 60, 10, true], ["popout", 0, 432, false], ["drawerOut", 432, 0, true]]) {
    const path = { from, to, curve: motion.curve[token], ms: motion.duration[token], rebound: withRebound ? rebound : undefined };
    const travel = Math.abs(to - from);
    const edge = (t) => (edgeAt(path, t).edge - from) / (to - from);
    const reference = tokenMotion({ curve: path.curve, ms: path.ms, rebound: withRebound ? { nudgePx: rebound.nudge, ms: rebound.ms, curve: rebound.curve } : undefined });
    assert.deepEqual(predictMotion(edge, travel), predictMotion(reference, travel), `${token} ${from} → ${to}`);
  }
});
