import assert from "node:assert/strict";
import { test } from "node:test";
import * as R from "./reference.mjs";

test("reference takes --capture and the --vm the Windows side passes, nothing else", () => {
  assert.deepEqual(R.parseReferenceArgs([]), { capture: false, vm: null });
  assert.deepEqual(R.parseReferenceArgs(["--capture", "--vm", "/nix/store/x-vm"]), { capture: true, vm: "/nix/store/x-vm" });
  assert.throws(() => R.parseReferenceArgs(["--selftest"]), /unknown argument --selftest/);
  assert.throws(() => R.parseReferenceArgs(["--vm"]), /unknown argument --vm/);
});

test("a command for the session user runs as that user with the session's Wayland and Hyprland environment", () => {
  const argv = R.referenceUser("caelestia shell -s");
  assert.equal(argv[0], "/run/current-system/sw/bin/bash");
  assert.match(argv[2], /setpriv --reuid=ely /);
  assert.match(argv[2], /WAYLAND_DISPLAY=wayland-1 HYPRLAND_INSTANCE_SIGNATURE=\$\(ls \/run\/user\/\$\(id -u ely\)\/hypr \| head -n 1\);/);
  assert.match(argv[2], /caelestia shell -s' 2>&1$/);
});

test("the pointer maps the screen's first and last pixel to the tablet's 0 and 0x7fff", () => {
  assert.deepEqual(R.pointerTo(0, 799, 1280, 800), [
    { type: "abs", data: { axis: "x", value: 0 } },
    { type: "abs", data: { axis: "y", value: 0x7fff } },
  ]);
  assert.equal(R.pointerTo(640, 0, 1280, 800)[0].data.value, Math.round((640 * 0x7fff) / 1279));
});

test("typing presses shift for capitals and symbols and refuses characters it has no key for", () => {
  const steps = R.typing(">A1");
  assert.deepEqual(
    steps.map((events) => events.map((e) => `${e.data.down ? "+" : "-"}${e.data.key.data}`).join(" ")),
    ["+shift +dot -dot -shift", "+shift +a -a -shift", "+1 -1"],
  );
  assert.throws(() => R.typing("é"), /no key for "é"/);
});

test("frame names sort by index and carry the time since the step began", () => {
  assert.equal(R.frameName(7, 123.456), "0007_000123.5ms.png");
  const names = [R.frameName(10, 1000), R.frameName(2, 16.7)];
  assert.deepEqual(names.toSorted(), [R.frameName(2, 16.7), R.frameName(10, 1000)]);
});

test("interval statistics give count, mean, median and the largest gap", () => {
  assert.equal(R.intervalStats([5]), null);
  assert.deepEqual(R.intervalStats([0, 10, 30, 40]), { count: 3, meanMs: 13.3, medianMs: 10, maxMs: 20 });
  assert.deepEqual(R.intervalStats([0, 10, 30]), { count: 2, meanMs: 15, medianMs: 15, maxMs: 20 });
});

test("framemd5 output becomes each frame's time since the first frame and whether it differs from the frame before", () => {
  const text = ["#format: frame checksums", "#version: 2", "#hash: MD5", "#tb 0: 1/1000000", "#media_type 0: video", "#stream#, dts, pts, duration, size, hash", "0, 2000000, 2000000, 1, 4096000, aa", "0, 2045500, 2045500, 1, 4096000, bb", "0, 2100000, 2100000, 1, 4096000, bb", ""].join("\n");
  assert.deepEqual(R.framesFromMd5(text), [
    { ms: 0, changed: true, hash: "aa" },
    { ms: 45.5, changed: true, hash: "bb" },
    { ms: 100, changed: false, hash: "bb" },
  ]);
  assert.throws(() => R.framesFromMd5("0, 1, 1, 1, 1, aa\n"), /no #tb 0/);
});

test("the select filters keep exactly the changed frames, at most 100 terms each, the most ffmpeg 9.0.2 parses in one expression", () => {
  assert.deepEqual(R.changedSelects([{ changed: true }, { changed: false }, { changed: true }]), ["select='eq(n,0)+eq(n,2)'"]);
  assert.throws(() => R.changedSelects([]), /no changed frame/);
  const many = Array.from({ length: 250 }, (_, i) => ({ changed: i % 2 === 0 }));
  const filters = R.changedSelects(many);
  assert.equal(filters.length, 2);
  assert.equal(filters[0].split("+").length, 100);
  assert.equal(filters[1].split("+").length, 25);
  assert.ok(filters[0].endsWith("+eq(n,198)'") && filters[1].startsWith("select='eq(n,200)+"));
  const kept = filters.flatMap((filter) => [...filter.matchAll(/eq\(n,(\d+)\)/g)].map((m) => Number(m[1])));
  assert.deepEqual(kept, many.flatMap((frame, i) => (frame.changed ? [i] : [])));
});

test("a sequence whose frames after the first never change fails instead of passing as evidence", () => {
  const still = [{ ms: 0, changed: true }, { ms: 40, changed: false }, { ms: 80, changed: false }];
  assert.throws(() => R.changesOf(still, "notifications/clear"), /notifications\/clear: nothing on screen changed in 3 frames/);
  assert.throws(() => R.changesOf([{ ms: 0, changed: true }], "x"), /nothing on screen changed/);
  const moving = [{ ms: 0, changed: true }, { ms: 40, changed: true }, { ms: 80, changed: false }, { ms: 120, changed: true }];
  assert.deepEqual(R.changesOf(moving, "x"), [moving[1], moving[3]]);
});

test("IPC targets are read from target lines only, not from an error that mentions the word", () => {
  const listing = "target drawers\n  function toggle(drawer: string): void\ntarget lock\n  function lock(): void\n";
  assert.deepEqual(R.ipcTargets(listing), ["drawers", "lock"]);
  assert.deepEqual(R.ipcTargets("No running instances for target caelestia\n"), []);
  assert.deepEqual(R.ipcTargets(""), []);
});

test("an observation names one frame by a rule that holds across re-captures, and fails when the rule finds none", () => {
  const frames = [
    { file: "a", ms: 0, changed: true },
    { file: "a", ms: 40, changed: false },
    { file: "b", ms: 300, changed: true },
    { file: "c", ms: 420, changed: true },
    { file: "d", ms: 520, changed: true },
    { file: "d", ms: 900, changed: false },
  ];
  assert.equal(R.observedFrame(frames, { afterFirstChangeMs: 150 }).file, "c");
  assert.equal(R.observedFrame(frames, { afterFirstChangeMs: 0 }).file, "b");
  assert.throws(() => R.observedFrame(frames, { afterFirstChangeMs: 220 }), /220 ms after the first change is past the last change at 520 ms/);
  assert.throws(() => R.observedFrame(frames.slice(0, 2), { afterFirstChangeMs: 0 }), /no change after the first frame/);
  assert.throws(() => R.observedFrame(frames, { settled: true }), /unknown observation rule/);
  assert.throws(() => R.observedFrame(frames, {}), /unknown observation rule/);
});

test("an observed frame maps to the number ffmpeg gave the changed frame it shows", () => {
  const frames = [{ changed: true }, { changed: false }, { changed: true }, { changed: false }, { changed: true }];
  assert.deepEqual([0, 1, 2, 3, 4].map((i) => R.exportedFrameNumber(frames, i)), [0, 0, 1, 1, 2]);
});

test("a rest in a region picks the region's first still stretch away from how it looked before the action, whatever moves outside it", () => {
  // The reviewer's case: outside the region a clock redraws every 200 ms; inside, the OSD opens, stays, hides again, and the screen is then still for long.
  const region = (ms) => (ms < 1500 ? "empty" : ms < 1600 ? "opening" : ms < 1770 ? "opening-2" : ms < 3150 ? "shown" : ms < 3222 ? "hiding" : "empty");
  const frames = [];
  for (let ms = 0; ms <= 6400; ms += 50) frames.push({ ms, hash: region(ms), changed: ms === 0 || region(ms) !== region(ms - 50) });
  const rest = { restMs: 600, withinMs: 1000 };
  const picked = R.observedFrame(frames, rest, { actionEndMs: 1400 });
  assert.equal(picked.hash, "shown");
  assert.equal(picked.ms, 1800);
  assert.throws(() => R.observedFrame(frames, { restMs: 1500, withinMs: 1000 }, { actionEndMs: 1400 }), /no stretch of 1500 ms in the region that differs from before the action/);
  const backAtOnce = frames.map((frame) => ({ ...frame, hash: frame.hash === "shown" ? "empty" : frame.hash }));
  assert.throws(() => R.observedFrame(backAtOnce, rest, { actionEndMs: 1400 }), /no stretch of 600 ms/);
  const untouched = frames.map((frame, i) => ({ ...frame, hash: "empty", changed: i === 0 }));
  assert.throws(() => R.observedFrame(untouched, rest, { actionEndMs: 1400 }), /no change after the first frame/);
  const returns = frames.map((frame) => ({ ...frame, hash: frame.ms === 1500 ? "flicker" : "empty", changed: frame.ms === 0 || frame.ms === 1500 || frame.ms === 1550 }));
  assert.throws(() => R.observedFrame(returns, rest, { actionEndMs: 1400 }), /no stretch of 600 ms/);
  assert.throws(() => R.observedFrame(frames, { restMs: 600 }, { actionEndMs: 1400 }), /a rest needs withinMs/);
});

test("corner coverage of the pixel k in from both edges is full, none or partial for radius r", () => {
  assert.equal(R.cornerCoverage(16, 3), "none");
  assert.equal(R.cornerCoverage(8, 3), "full");
  assert.equal(R.cornerCoverage(16, 4), "partial");
  assert.equal(R.cornerCoverage(16, 5), "full");
  assert.equal(R.cornerCoverage(25, 7), "partial");
  assert.equal(R.cornerCoverage(35, 9), "none");
  assert.equal(R.cornerCoverage(25, 8), "full");
  assert.equal(R.cornerCoverage(16, 20), "full", "past the arc the pixel is on the straight edge");
  for (let r = 1; r <= 60; r++) for (let k = 0; k < 60; k++) {
    const kind = R.cornerCoverage(r, k);
    const far = Math.hypot(r - k, r - k) <= r || k >= r;
    const near = Math.hypot(r - k - 1, r - k - 1) >= r && k + 1 <= r;
    assert.equal(kind, far ? "full" : near ? "none" : "partial", `r ${r} k ${k}`);
  }
});

test("a rest must begin within withinMs of the action's end, so a still picture after the OSD has hidden again is never taken for it", () => {
  const series = (stateAt, endMs) => {
    const frames = [];
    for (let ms = 0; ms <= endMs; ms += 50) frames.push({ ms, hash: stateAt(ms), changed: ms === 0 || stateAt(ms) !== stateAt(ms - 50) });
    return frames;
  };
  const rest = { restMs: 600, withinMs: 1000 };
  // The reviewer's second case: the OSD opens and stays, hides, then a line drawn across the region keeps changing until it stops at 5100 ms.
  const openStayHideThenOther = series((ms) => (ms < 700 ? "empty" : ms < 850 ? "opening" : ms < 2900 ? "shown" : ms < 2950 ? "hiding" : ms < 5100 ? `line-${Math.floor(ms / 200)}` : "line-still"), 6400);
  assert.equal(R.observedFrame(openStayHideThenOther, rest, { actionEndMs: 809.5 }).hash, "shown");
  // Something else changes in the region from the start until late, so its first still stretch begins long after the action.
  const busyUntilLate = series((ms) => (ms < 5100 ? `line-${Math.floor(ms / 200)}` : "line-still"), 6400);
  assert.throws(() => R.observedFrame(busyUntilLate, rest, { actionEndMs: 809.5 }), /the region came to rest at 5100 ms, past 1809.5 ms \(1000 ms after the action ended\)/);
});

test("the windows over a region are those mapped on a shown workspace or pinned whose rectangle meets it", () => {
  const monitors = [{ activeWorkspace: { address: "0xa" }, specialWorkspace: { address: "" } }];
  const client = (title, at, size, workspace = "0xa", more = {}) => ({ class: "foot", title, at, size, mapped: true, hidden: false, pinned: false, workspace: { address: workspace }, ...more });
  const region = { x: 1200, y: 210, w: 80, h: 380 };
  const clients = [
    client("full", [80, 30], [1180, 760]),
    client("left", [80, 30], [560, 760]),
    client("touching", [1180, 30], [20, 760]),
    client("other workspace", [80, 30], [1180, 760], "0xb"),
    client("hidden", [80, 30], [1180, 760], "0xa", { hidden: true }),
    client("pinned", [1210, 300], [40, 40], "0xb", { pinned: true }),
  ];
  assert.deepEqual(R.windowsOverRegion(clients, monitors, region).map((c) => c.title), ["full", "pinned"]);
  assert.deepEqual(R.windowsOverRegion([], monitors, region), []);
  const special = [{ activeWorkspace: { address: "0xa" }, specialWorkspace: { address: "0xs" } }];
  assert.deepEqual(R.windowsOverRegion([client("scratch", [1100, 100], [150, 150], "0xs")], special, region).map((c) => c.title), ["scratch"]);
});
