import assert from "node:assert/strict";
import { existsSync, mkdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import path from "node:path";
import { after, test } from "node:test";
import { fileURLToPath } from "node:url";
import { captureRuns, holdLock } from "./reference-run.mjs";

const repo = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..", "..");
const work = path.join(repo, ".cache", `reference-run-test-${process.pid}`);
after(() => rmSync(work, { recursive: true, force: true }));

const index = (firstChangeMs) => ({ actionStartMs: 1, actionEndMs: 2, firstChangeMs, lastChangeMs: firstChangeMs + 100, frames: [] });
/** Stands in for one capture: writes a frame and one sequence's index.json under outDir. */
function fakeCapture(calls) {
  return async (outDir) => {
    calls.push(outDir);
    mkdirSync(path.join(outDir, "osd", "open-ipc"), { recursive: true });
    writeFileSync(path.join(outDir, "osd", "open-ipc", "index.json"), JSON.stringify(index(calls.length * 10)));
    return 0;
  };
}

test("a batch whose lock is held elsewhere fails before it deletes or writes anything", async () => {
  const root = path.join(work, "busy");
  mkdirSync(path.join(root, "1"), { recursive: true });
  writeFileSync(path.join(root, "1", "first.png"), "evidence of the batch that holds the lock");
  const calls = [];
  const lock = () => {
    throw new Error("another capture is running");
  };
  await assert.rejects(captureRuns(root, 2, { lock, captureOne: fakeCapture(calls) }), /another capture is running/);
  assert.equal(readFileSync(path.join(root, "1", "first.png"), "utf8"), "evidence of the batch that holds the lock");
  assert.deepEqual(calls, []);
});

test("a batch takes its lock before emptying its directory, captures each run into its own and sums the moments up", async () => {
  const root = path.join(work, "batch");
  mkdirSync(path.join(root, "9"), { recursive: true });
  writeFileSync(path.join(root, "9", "stale.png"), "");
  const calls = [];
  let staleWhenLocked = null;
  const lock = () => {
    staleWhenLocked = existsSync(path.join(root, "9", "stale.png"));
  };
  assert.equal(await captureRuns(root, 2, { lock, captureOne: fakeCapture(calls) }), 0);
  assert.equal(staleWhenLocked, true);
  assert.equal(existsSync(path.join(root, "9")), false);
  assert.deepEqual(calls, [path.join(root, "1"), path.join(root, "2")]);
  const summary = JSON.parse(readFileSync(path.join(root, "summary.json"), "utf8"));
  assert.deepEqual(summary["osd/open-ipc"].firstChangeMs.values, [10, 20]);
});

test("a batch stops at the first run that fails and writes no summary", async () => {
  const root = path.join(work, "failing");
  const calls = [];
  const captureOne = async (outDir) => {
    calls.push(outDir);
    return 1;
  };
  assert.equal(await captureRuns(root, 3, { lock: () => {}, captureOne }), 1);
  assert.equal(calls.length, 1);
  assert.equal(existsSync(path.join(root, "summary.json")), false);
});

const linuxOnly = process.platform === "linux" ? {} : { skip: "flock(1) is Linux" };

test("the capture lock is exclusive while this process holds it", linuxOnly, () => {
  const lock = path.join(work, "capture.lock");
  holdLock(lock, "held");
  assert.throws(() => holdLock(lock, "another capture of this worktree is running"), /another capture of this worktree is running/);
});
