import assert from "node:assert/strict";
import { test } from "node:test";
import * as R from "./reference.mjs";

test("reference takes --capture, --runs with it and the --vm the Windows side passes, nothing else", () => {
  assert.deepEqual(R.parseReferenceArgs([]), { capture: false, runs: null, vm: null });
  assert.deepEqual(R.parseReferenceArgs(["--capture", "--vm", "/nix/store/x-vm"]), { capture: true, runs: null, vm: "/nix/store/x-vm" });
  assert.deepEqual(R.parseReferenceArgs(["--capture", "--runs", "5"]), { capture: true, runs: 5, vm: null });
  assert.throws(() => R.parseReferenceArgs(["--runs", "5"]), /--runs needs --capture/);
  assert.equal(R.parseReferenceArgs(["--capture", "--runs", String(R.MAX_RUNS)]).runs, R.MAX_RUNS);
  for (const bad of ["0", "-1", "2.5", "five", "1e3", String(R.MAX_RUNS + 1), "9".repeat(310)]) {
    assert.throws(() => R.parseReferenceArgs(["--capture", "--runs", bad]), new RegExp(`--runs takes a whole number from 1 to ${R.MAX_RUNS}`));
  }
  assert.throws(() => R.parseReferenceArgs(["--capture", "--runs"]), /unknown argument --runs/);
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
    { ms: 0, changed: true },
    { ms: 45.5, changed: true },
    { ms: 100, changed: false },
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


test("timings over runs give each sequence's moments and first-to-last span as least, median and largest", () => {
  const index = (actionStartMs, actionEndMs, firstChangeMs, lastChangeMs) => ({ actionStartMs, actionEndMs, firstChangeMs, lastChangeMs, frames: [] });
  const runs = [
    { "osd/open-ipc": index(400, 500, 600, 900), "lock/unlock": index(1, 2, 3, 4) },
    { "osd/open-ipc": index(420, 520, 700, 950), "lock/unlock": index(1, 2, 3, 4) },
    { "osd/open-ipc": index(410, 510, 650, 1000), "lock/unlock": index(1, 2, 3, 4) },
    { "osd/open-ipc": index(430, 530, 640, 940.2), "lock/unlock": index(1, 2, 3, 4) },
  ];
  const summary = R.summarizeRuns(runs);
  assert.deepEqual(Object.keys(summary), ["lock/unlock", "osd/open-ipc"]);
  assert.deepEqual(summary["osd/open-ipc"], {
    runs: 4,
    actionStartMs: { min: 400, median: 415, max: 430, values: [400, 420, 410, 430] },
    actionEndMs: { min: 500, median: 515, max: 530, values: [500, 520, 510, 530] },
    firstChangeMs: { min: 600, median: 645, max: 700, values: [600, 700, 650, 640] },
    lastChangeMs: { min: 900, median: 945.1, max: 1000, values: [900, 950, 1000, 940.2] },
    spanMs: { min: 250, median: 300.1, max: 350, values: [300, 250, 350, 300.2] },
  });
  assert.equal(summary["lock/unlock"].spanMs.median, 1);
  assert.throws(() => R.summarizeRuns([]), /no runs/);
  assert.throws(() => R.summarizeRuns([runs[0], { "osd/open-ipc": runs[1]["osd/open-ipc"] }]), /run 2 differs from run 1: missing lock\/unlock; extra none/);
  assert.throws(() => R.summarizeRuns([runs[0], { ...runs[1], "x/y": index(1, 2, 3, 4) }]), /run 2 differs from run 1: missing none; extra x\/y/);
  assert.throws(() => R.summarizeRuns([{ "x/y": index(1, 2, null, null) }]), /x\/y in run 1: firstChangeMs is null/);
});

test("the median of an even count is the mean of the middle two", () => {
  assert.equal(R.median([3, 1, 2]), 2);
  assert.equal(R.median([4, 1, 3, 2]), 2.5);
  assert.throws(() => R.median([]), /median of nothing/);
});
