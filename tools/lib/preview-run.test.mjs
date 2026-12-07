import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { cpSync, mkdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import path from "node:path";
import readline from "node:readline";
import { after, test } from "node:test";
import { fileURLToPath } from "node:url";
import { pollUntil } from "./poll.mjs";
import { vmLayout } from "./preview.mjs";
import { GuestSync, preview, selftest } from "./preview-run.mjs";
import { groupAlive, supervise } from "./vm-supervisor.mjs";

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
      t.mock.method(process.stderr, "write", (chunk, ...rest) => {
        logged.push(String(chunk));
        rest.find((arg) => typeof arg === "function")?.();
        return true;
      });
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

test("when the tool's stdout breaks while the VM runs on, stderr says why, the VM's processes are ended and the lock is free", { ...linuxOnly, timeout: 60000 }, async () => {
  // A copy of tools/ in its own worktree, so that its preview lock and VM files are not this worktree's.
  const worktree = path.join(work, "stdout-breaks");
  cpSync(path.join(repo, "tools"), path.join(worktree, "tools"), { recursive: true });
  mkdirSync(path.join(worktree, "shell"), { recursive: true });
  writeFileSync(path.join(worktree, "shell", "shell.qml"), "");
  const vm = path.join(worktree, "fake-vm");
  const pidFile = path.join(worktree, "vm.pid");
  mkdirSync(path.join(vm, "bin"), { recursive: true });
  // Stands in for the run script: prints on and on until it is ended.
  writeFileSync(
    path.join(vm, "bin", "run-fake-vm"),
    `#!${process.execPath}\nrequire("node:fs").writeFileSync(${JSON.stringify(pidFile)}, String(process.pid));\nsetInterval(() => console.log("vm output"), 20);\n`,
    { mode: 0o755 },
  );
  const tool = spawn(process.execPath, [path.join(worktree, "tools", "preview.mjs"), "--vm", vm, "--changes-on-stdin"], { cwd: worktree, stdio: ["pipe", "pipe", "pipe"] });
  let stderr = "";
  tool.stderr.on("data", (chunk) => (stderr += chunk));
  const exited = new Promise((resolve) => tool.once("exit", (code, signal) => resolve(code ?? signal)));
  // Broken once the VM runs: after its first line of output.
  await new Promise((resolve) => readline.createInterface({ input: tool.stdout }).on("line", (line) => line === "vm output" && resolve()));
  tool.stdout.destroy();
  const code = await exited;
  assert.equal(code, 1, stderr);
  assert.match(stderr, /^\[preview\] preview: FAIL: forwarding the VM supervisor's stdout: .*EPIPE.*; the VM exited with signal SIGTERM$/m);
  assert.match(stderr, /^preview: writing to stdout failed: .*EPIPE/m);
  assert.doesNotMatch(stderr, /^\s+at /m, "no uncaught error's stack");
  assert.equal(groupAlive(Number(readFileSync(pidFile, "utf8"))), false);
  const next = supervise({ lock: vmLayout(worktree, "preview").lock, busy: "busy" });
  await next.locked();
  next.stop();
  tool.stdin.end();
});

test("a failure before the VM starts frees the lock before its report is written, also while stderr takes nothing", { ...linuxOnly, timeout: 60000 }, async (t) => {
  const worktree = path.posix.join(work, "slow-report");
  mkdirSync(path.join(worktree, "shell"), { recursive: true });
  const lock = vmLayout(worktree, "preview").lock;
  const written = [];
  const held = [];
  const locked = Promise.withResolvers();
  t.mock.method(console, "log", (line) => line.startsWith("[preview] locked ") && locked.resolve());
  t.mock.method(process.stderr, "write", (chunk, ...rest) => {
    written.push(String(chunk));
    held.push(rest.find((arg) => typeof arg === "function"));
    return true;
  });
  let code = null;
  const run = preview(path.posix.join(work, "no-vm"), worktree, false, { rmSync: injected }).then((value) => {
    code = value;
  });
  await locked.promise;
  const freed = await pollUntil(
    async () => {
      const next = supervise({ lock, busy: "busy" });
      try {
        await next.locked();
      } catch (error) {
        if (error.message !== "busy") throw error;
        return false;
      }
      next.stop();
      await next.finished();
      return true;
    },
    { timeoutMs: 20000, intervalMs: 100, what: `${lock} to be free while stderr takes nothing` },
  ).catch((error) => error);
  const before = { freed, code };
  for (const done of held.splice(0)) done?.();
  t.mock.method(process.stderr, "write", (chunk, ...rest) => {
    written.push(String(chunk));
    rest.find((arg) => typeof arg === "function")?.();
    return true;
  });
  await run;
  t.mock.restoreAll();
  assert.equal(before.freed, true, String(before.freed));
  assert.equal(before.code, null, "the report waits for stderr");
  assert.equal(code, 1);
  assert.match(written.join(""), /^\[preview\] preview: FAIL: injected failure: no space left on device$/m);
});
