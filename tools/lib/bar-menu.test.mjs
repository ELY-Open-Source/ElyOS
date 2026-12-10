// The tray menu's geometry (shell/modules/bar/menu.mjs): checked here because verify's node-test runs tools/lib/*.test.mjs.
import assert from "node:assert/strict";
import { test } from "node:test";
import { flyout, inSafeTriangle, nearSide } from "../../shell/modules/bar/menu.mjs";

// A fixed sequence, so a failure repeats.
function random(seed) {
  let state = seed;
  return () => {
    state = (state * 1103515245 + 12345) % 2147483648;
    return state / 2147483648;
  };
}

function cases(seed, count) {
  const next = random(seed);
  return Array.from({ length: count }, () => {
    const apex = { x: next() * 400, y: next() * 800 };
    const right = next() < 0.5;
    const top = next() * 800;
    const side = { x: apex.x + (right ? 1 : -1) * (1 + next() * 300), top: top, bottom: top + 1 + next() * 400 };
    return { apex, side, next };
  });
}

test("every point between the apex and the near side is in the triangle", () => {
  for (const { apex, side, next } of cases(1, 2000)) {
    const [a, b] = [next(), next()];
    const [u, v] = a + b > 1 ? [1 - a, 1 - b] : [a, b];
    const point = { x: apex.x + u * (side.x - apex.x) + v * (side.x - apex.x), y: apex.y + u * (side.top - apex.y) + v * (side.bottom - apex.y) };
    assert.ok(inSafeTriangle(point, apex, side), JSON.stringify({ point, apex, side }));
  }
});

test("the apex and the near side's ends are in the triangle", () => {
  for (const { apex, side } of cases(2, 500)) {
    for (const point of [apex, { x: side.x, y: side.top }, { x: side.x, y: side.bottom }]) assert.ok(inSafeTriangle(point, apex, side), JSON.stringify({ point, apex, side }));
  }
});

test("points past the near side, behind the apex, or above or below the side's span there are out", () => {
  for (const { apex, side, next } of cases(3, 2000)) {
    const toward = Math.sign(side.x - apex.x);
    const past = { x: side.x + toward * (0.5 + next() * 100), y: side.top + next() * (side.bottom - side.top) };
    const behind = { x: apex.x - toward * (0.5 + next() * 100), y: apex.y };
    const above = { x: side.x, y: side.top - 0.5 - next() * 100 };
    const below = { x: side.x, y: side.bottom + 0.5 + next() * 100 };
    for (const point of [past, behind, above, below]) assert.ok(!inSafeTriangle(point, apex, side), JSON.stringify({ point, apex, side }));
  }
});

test("straight down from the apex, toward a side that is not below it, is out", () => {
  const apex = { x: 100, y: 50 };
  const side = { x: 200, top: 34, bottom: 200 };
  for (let dy = 1; dy <= 100; dy++) assert.ok(!inSafeTriangle({ x: 100, y: 50 + dy }, apex, side), dy);
});

test("a child menu flies out on the right with its top at the parent item's top", () => {
  const at = flyout({ x: 60, y: 100, width: 200, height: 300 }, 140, { width: 180, height: 120 }, { width: 1280, height: 800 }, true);
  assert.deepEqual(at, { x: 260, y: 140, right: true });
});

// TrayMenu caps a child menu at the screen's width, so sizes run up to it.
test("where the screen ends on the right, the child menu goes left of the parent, and never past the screen's edges", () => {
  const screen = { width: 1280, height: 800 };
  for (const { next } of cases(4, 2000)) {
    const parent = { x: next() * 1200, y: 0, width: 50 + next() * 800, height: 200 };
    const size = { width: 50 + next() * (screen.width - 50), height: 100 };
    const at = flyout(parent, 100, size, screen, true);
    const fits = parent.x + parent.width + size.width <= screen.width;
    const inside = { at, parent, size };
    assert.equal(at.right, fits, JSON.stringify(inside));
    assert.ok(at.x >= 0 && (fits || at.x <= parent.x), JSON.stringify(inside));
    assert.ok(at.x + size.width <= screen.width, JSON.stringify(inside));
    // Touching the parent on the side it goes to, unless the screen's left edge stops it.
    if (fits) assert.equal(at.x, parent.x + parent.width);
    else if (parent.x >= size.width) assert.equal(at.x + size.width, parent.x);
    else assert.equal(at.x, 0);
  }
});

test("a child menu past the screen's bottom moves up to end there; one as tall as the screen, its most (TrayMenu scrolls taller ones), starts at the top", () => {
  const screen = { width: 1280, height: 800 };
  for (const { next } of cases(5, 2000)) {
    const size = { width: 100, height: 10 + next() * (screen.height - 10) };
    const top = next() * 800;
    const at = flyout({ x: 60, y: 0, width: 200, height: 800 }, top, size, screen, true);
    const inside = { at, size, top };
    assert.ok(at.y >= 0 && at.y + size.height <= screen.height, JSON.stringify(inside));
    assert.equal(at.y, top + size.height <= screen.height ? top : screen.height - size.height, JSON.stringify(inside));
  }
  assert.equal(flyout({ x: 60, y: 0, width: 200, height: 800 }, 300, { width: 100, height: 800 }, screen, true).y, 0);
});

test("a child menu of one that went left goes left too, and right only where the screen's left edge comes first", () => {
  const screen = { width: 1280, height: 800 };
  for (const { next } of cases(6, 2000)) {
    const parent = { x: next() * 1200, y: 0, width: 50 + next() * 800, height: 200 };
    const size = { width: 50 + next() * (screen.width - 50), height: 100 };
    const at = flyout(parent, 100, size, screen, false);
    const inside = JSON.stringify({ at, parent, size });
    if (parent.x >= size.width) assert.deepEqual([at.right, at.x + size.width], [false, parent.x], inside);
    else if (parent.x + parent.width + size.width <= screen.width) assert.deepEqual([at.right, at.x], [true, parent.x + parent.width], inside);
    else assert.deepEqual([at.right, at.x], [false, 0], inside);
  }
});

test("a child menu as wide as the screen, its most, covers it from the left edge", () => {
  const screen = { width: 1280, height: 800 };
  assert.deepEqual(flyout({ x: 60, y: 0, width: 300, height: 800 }, 100, { width: 1280, height: 400 }, screen, true), { x: 0, y: 100, right: false });
});

test("the near side is the child menu's edge that faces the parent", () => {
  const child = { x: 300, y: 40, width: 150, height: 90 };
  assert.deepEqual(nearSide(child, true), { x: 300, top: 40, bottom: 130 });
  assert.deepEqual(nearSide(child, false), { x: 450, top: 40, bottom: 130 });
});
