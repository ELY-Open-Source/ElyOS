// The tray menu's geometry (shell/modules/bar/menu.mjs): checked here because verify's node-test runs tools/lib/*.test.mjs.
import assert from "node:assert/strict";
import { test } from "node:test";
import { closes, flyout, inSafeTriangle, leftSince, nearSide, room } from "../../shell/modules/bar/menu.mjs";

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

// TrayMenu caps a child menu at room(), so sizes run up to it.
function sized(next, screen) {
  const parent = { x: next() * 1200, y: 0, width: 50 + next() * 800, height: 200 };
  return { parent, size: { width: next() * room(parent, screen).width, height: 100 } };
}

test("where the screen ends on the right, the child menu goes left of the parent; it touches the parent, stays on the screen and covers no part of the parent", () => {
  const screen = { width: 1280, height: 800 };
  for (const { next } of cases(4, 2000)) {
    const { parent, size } = sized(next, screen);
    const at = flyout(parent, 100, size, screen, true);
    const fits = parent.x + parent.width + size.width <= screen.width;
    const inside = JSON.stringify({ at, parent, size });
    assert.equal(at.right, fits, inside);
    assert.ok(at.x >= 0 && at.x + size.width <= screen.width, inside);
    assert.ok(at.x + size.width <= parent.x || at.x >= parent.x + parent.width, inside);
    assert.equal(fits ? at.x : at.x + size.width, fits ? parent.x + parent.width : parent.x, inside);
  }
});

test("a child menu exactly at its cap, at fractional places, goes to the side that fits and stays on the screen", () => {
  const screen = { width: 400, height: 250 };
  assert.deepEqual(flyout({ x: 60.2, y: 40, width: 64.1, height: 200 }, 40, room({ x: 60.2, y: 40, width: 64.1, height: 200 }, screen), screen, true).right, true);
  for (const { next } of cases(7, 2000)) {
    const parent = { x: next() * 300, y: 0, width: 1 + next() * 99, height: 200 };
    for (const toRight of [true, false]) {
      const size = room(parent, screen);
      const at = flyout(parent, 0, size, screen, toRight);
      const inside = JSON.stringify({ at, parent, size });
      assert.ok(at.x >= 0 && at.x + size.width <= screen.width + 1e-9, inside);
      assert.ok(at.x + size.width <= parent.x || at.x >= parent.x + parent.width, inside);
    }
  }
});

test("a child menu's room is the wider side of the parent and the screen's height", () => {
  const screen = { width: 1280, height: 800 };
  assert.deepEqual(room({ x: 900, y: 40, width: 300, height: 200 }, screen), { width: 900, height: 800 });
  assert.deepEqual(room({ x: 100, y: 40, width: 300, height: 200 }, screen), { width: 880, height: 800 });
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

test("a child menu of one that went left goes left too, and right only where the parent is too near the screen's left edge", () => {
  const screen = { width: 1280, height: 800 };
  for (const { next } of cases(6, 2000)) {
    const { parent, size } = sized(next, screen);
    const at = flyout(parent, 100, size, screen, false);
    const inside = JSON.stringify({ at, parent, size });
    if (parent.x >= size.width) assert.deepEqual([at.right, at.x + size.width], [false, parent.x], inside);
    else assert.deepEqual([at.right, at.x], [true, parent.x + parent.width], inside);
  }
});

test("a child menu as wide as its room fills the side between the parent and the screen's edge", () => {
  const screen = { width: 1280, height: 800 };
  const parent = { x: 900, y: 40, width: 300, height: 200 };
  assert.deepEqual(flyout(parent, 100, { width: room(parent, screen).width, height: 400 }, screen, true), { x: 0, y: 100, right: false });
});

test("the near side is the child menu's edge that faces the parent", () => {
  const child = { x: 300, y: 40, width: 150, height: 90 };
  assert.deepEqual(nearSide(child, true), { x: 300, top: 40, bottom: 130 });
  assert.deepEqual(nearSide(child, false), { x: 450, top: 40, bottom: 130 });
});

// The close delay as a sequence of settles at increasing times, each finding the pointer on or off the open entry, its child menus and the triangle.
test("a child menu closes exactly when the pointer has been off for the delay since it last left, never sooner, and never when it never left", () => {
  const delay = 300;
  for (const { next } of cases(8, 2000)) {
    let left = 0;
    let was = next() < 0.5;
    let departed = null;
    let t = 1000;
    for (let step = 0; step < 12; step++) {
      t += Math.floor(next() * 250);
      const inside = next() < 0.4;
      left = leftSince(left, was, inside, t);
      if (inside) departed = null;
      else if (was) departed = t;
      was = inside;
      const at = t + Math.floor(next() * 400);
      const expected = departed !== null && at - departed >= delay;
      assert.equal(closes(left, at, delay), expected, JSON.stringify({ step, left, departed, at }));
    }
  }
});

test("the pointer coming back cancels the time, and leaving again starts it over", () => {
  let left = leftSince(0, true, false, 1000);
  assert.equal(left, 1000);
  left = leftSince(left, false, true, 1100);
  assert.equal(left, 0);
  left = leftSince(left, true, false, 1250);
  assert.deepEqual([closes(left, 1300, 300), closes(left, 1549, 300), closes(left, 1550, 300)], [false, false, true]);
  assert.equal(leftSince(0, false, false, 2000), 0);
});
