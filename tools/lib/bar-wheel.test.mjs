// The bar's wheel direction (shell/modules/bar/wheel.mjs): checked here because verify's node-test runs tools/lib/*.test.mjs.
import assert from "node:assert/strict";
import { test } from "node:test";
import { wheelStep } from "../../shell/modules/bar/wheel.mjs";

const deltas = [-1200, -120, -15, -1, -0.5, 0.5, 1, 15, 120, 1200];

test("a wheel event steps by the sign of its vertical angle delta, whatever the pixel delta", () => {
  for (const angle of deltas) {
    for (const pixel of [0, ...deltas]) assert.equal(wheelStep(angle, pixel), Math.sign(angle), `angle ${angle}, pixel ${pixel}`);
  }
});

test("without an angle delta the pixel delta gives the direction", () => {
  for (const pixel of deltas) assert.equal(wheelStep(0, pixel), Math.sign(pixel), `pixel ${pixel}`);
});

test("a zero-delta event, such as Qt Wayland's end of a touchpad scroll, is no step", () => {
  for (const [angle, pixel] of [[0, 0], [-0, 0], [0, -0], [-0, -0]]) assert.equal(wheelStep(angle, pixel), 0);
});
