// The top bar's layout (shell/modules/bar/layout.mjs): checked here because verify's node-test runs tools/lib/*.test.mjs.
import assert from "node:assert/strict";
import { test } from "node:test";
import { centred, fold, keeps } from "../../shell/modules/bar/layout.mjs";

// A fixed sequence, so a failure repeats.
function random(seed) {
  let state = seed;
  return () => {
    state = (state * 1103515245 + 12345) % 2147483648;
    return state / 2147483648;
  };
}

const STEP = 26;
const EXTRA = 8;
const LEAST = 120;
const width = (items) => (items === 0 ? 0 : items * STEP + EXTRA);

test("the tray folds only when the title would get less than its least, and then as little as it can", () => {
  const next = random(1);
  for (let i = 0; i < 5000; i++) {
    const free = Math.round(next() * 1200) - 100;
    const count = Math.floor(next() * 12);
    const result = fold(free, count, STEP, EXTRA, LEAST);
    const context = JSON.stringify({ free, count, result });
    assert.ok(result.title >= 0 && result.shown >= 0 && result.shown <= count, context);
    if (result.shown === count) {
      assert.equal(result.shown, count, context);
      assert.ok(count === 0 || result.title >= LEAST, context);
      assert.equal(result.title, Math.max(0, free - width(count)), context);
      continue;
    }
    assert.ok(result.shown < count, context);
    assert.ok(free - width(count) < LEAST, context);
    const used = width(result.shown + 1);
    assert.equal(result.title, Math.max(0, free - used), context);
    // The title keeps its least unless no icon is left beside the more item; one icon more would take it below.
    assert.ok(result.title >= LEAST || result.shown === 0, context);
    assert.ok(result.shown === count - 1 || free - width(result.shown + 2) < LEAST, context);
  }
});

test("without tray icons the title takes all the room", () => {
  for (const free of [-50, 0, 80, 500]) assert.deepEqual(fold(free, 0, STEP, EXTRA, LEAST), { shown: 0, title: Math.max(0, free) });
});

test("the temperature keeps its place while the tray, folded as far as it goes, still fits", () => {
  for (const count of [0, 1, 14]) {
    const least = count === 0 ? 0 : STEP + EXTRA;
    for (const spare of [-30, least - 1, least, least + 40]) {
      const kept = keeps(spare, count, STEP, EXTRA);
      assert.equal(kept, spare >= least, JSON.stringify({ spare, count }));
      // Kept, the folded tray and the title at 0 fit beside it.
      if (kept) assert.ok(fold(spare, count, STEP, EXTRA, 120).title >= 0 && spare - (count === 0 ? 0 : width(fold(spare, count, STEP, EXTRA, 120).shown + 1)) >= 0);
    }
  }
});

test("a popout stays between its bounds on 640, 1280 and 1920 wide screens, centred under its item where it fits", () => {
  const next = random(2);
  for (const screen of [640, 1280, 1920]) {
    const low = 60;
    const high = screen - 60;
    for (let i = 0; i < 2000; i++) {
      const centre = next() * screen;
      const size = 1 + Math.round(next() * (high - low - 1));
      const x = centred(centre, size, low, high);
      const context = JSON.stringify({ screen, centre, size, x });
      assert.ok(x >= low && x + size <= high, context);
      if (centre - size / 2 >= low && centre + size / 2 <= high) assert.equal(x, centre - size / 2, context);
    }
  }
});

test("a popout wider than its room starts at the low bound", () => {
  assert.equal(centred(300, 700, 60, 580), 60);
});
