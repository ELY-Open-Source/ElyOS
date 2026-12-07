// The control center's slider maths (shell/modules/control-center/slider.mjs): checked here because verify's node-test runs tools/lib/*.test.mjs.
import assert from "node:assert/strict";
import { test } from "node:test";
import { percentAt, step } from "../../shell/modules/control-center/slider.mjs";

test("a point on the track gives the whole percent nearest to it, clamped to 0–100", () => {
  for (const width of [1, 7, 100, 299.5, 348]) {
    for (let i = -20; i <= 120; i++) {
      const x = (i / 100) * width;
      const percent = percentAt(x, width);
      assert.ok(Number.isInteger(percent) && percent >= 0 && percent <= 100, `${x} of ${width}: ${percent}`);
      assert.ok(Math.abs(percent - Math.max(0, Math.min(100, (x / width) * 100))) <= 0.5 + 1e-9, `${x} of ${width}: ${percent}`);
    }
    assert.equal(percentAt(0, width), 0);
    assert.equal(percentAt(width, width), 100);
  }
});

test("a track without width is an error", () => {
  for (const width of [0, -1, NaN]) assert.throws(() => percentAt(1, width));
});

test("a step moves 5% in its direction and stops at the ends", () => {
  for (let percent = 0; percent <= 100; percent++) {
    assert.equal(step(percent, 1), Math.min(100, percent + 5));
    assert.equal(step(percent, -1), Math.max(0, percent - 5));
  }
  assert.equal(step(62.4, 1), 67);
});
