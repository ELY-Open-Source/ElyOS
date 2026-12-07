import assert from "node:assert/strict";
import { mkdirSync, rmSync, writeFileSync } from "node:fs";
import path from "node:path";
import { after, test } from "node:test";
import { fileURLToPath } from "node:url";
import { vmLayout } from "./preview.mjs";
import { GuestSync, preview, selftest } from "./preview-run.mjs";
import { supervise } from "./vm-supervisor.mjs";

/** An agent whose exec fails as a client does once a reply went missing. */
function brokenAgent() {
  const error = new Error("guest agent did not answer guest-exec-status within 30000 ms; later replies cannot be matched to requests");
  return { broken: error, exec: async () => Promise.reject(error) };
}

test("a sync failure that leaves the guest agent unusable is fatal; other failures are only reported", async () => {
  const errors = [];
  const fatal = [];
  const sync = new GuestSync("/w/shell", (error) => errors.push(error.message), (error) => fatal.push(error.message));
  sync.attach(brokenAgent());
  await sync.idle();
  assert.equal(fatal.length, 1);
  assert.match(fatal[0], /copying \. of shell\/ into the guest failed: .*later replies cannot be matched/);

  const reported = [];
  const fatal2 = [];
  const failing = new GuestSync("/w/shell", (error) => reported.push(error.message), (error) => fatal2.push(error.message));
  failing.attach({ broken: null, exec: async () => ({ code: 23, stdout: "rsync: some files vanished\n" }) });
  await failing.idle();
  assert.deepEqual(fatal2, []);
  assert.match(reported[0], /exited with 23: rsync: some files vanished/);
});

// Real processes: the VM supervisor needs flock(1), process groups and sessions, which are Linux.
const linuxOnly = process.platform === "linux" ? {} : { skip: "the VM supervisor's flock(1), process groups and sessions are Linux" };
const repo = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..", "..");
const work = path.join(repo, ".cache", `preview-run-test-${process.pid}`);
after(() => rmSync(work, { recursive: true, force: true }));

const injected = () => {
  throw Object.assign(new Error("injected failure: no space left on device"), { code: "ENOSPC" });
};
// A missing VM build fails where the run script is looked up.
const failures = [
  ["removing the old sockets", { rmSync: injected }, /injected failure/],
  ["creating directories", { mkdirSync: injected }, /injected failure/],
  ["finding the run script", {}, /ENOENT.*no-vm\/bin/],
];

for (const [mode, run] of [
  ["preview", preview],
  ["selftest", selftest],
]) {
  for (const [step, io, reason] of failures) {
    test(`${mode} that fails at ${step} ends at once with 1, reports it once and frees the lock`, { ...linuxOnly, timeout: 30000 }, async (t) => {
      const worktree = path.posix.join(work, `${mode}-${step.replaceAll(" ", "-")}`);
      mkdirSync(path.join(worktree, "shell"), { recursive: true });
      writeFileSync(path.join(worktree, "shell", "shell.qml"), "");
      const logged = [];
      t.mock.method(console, "log", (line) => logged.push(line));
      assert.equal(await run(path.posix.join(work, "no-vm"), worktree, false, io), 1);
      t.mock.restoreAll();
      const failed = logged.filter((line) => /FAIL|cannot start/.test(line));
      assert.equal(failed.length, 1, logged.join("\n"));
      assert.match(failed[0], reason);
      const next = supervise({ lock: vmLayout(worktree, mode).lock, busy: "busy" });
      await next.locked();
      next.stop();
    });
  }
}
