import assert from "node:assert/strict";
import { spawn, spawnSync } from "node:child_process";
import { cpSync, existsSync, mkdirSync, readFileSync, rmSync, statSync, writeFileSync } from "node:fs";
import path from "node:path";
import { after, test } from "node:test";
import { fileURLToPath } from "node:url";
import { pollUntil } from "./poll.mjs";
import { vmLayout } from "./preview.mjs";
import { GuestSync, preview, selftest } from "./preview-run.mjs";
import { groupAlive, LOG_TAIL_LINES, supervise } from "./vm-supervisor.mjs";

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
      await lockFree(vmLayout(worktree, mode).lock);
    });
  }
}

/** Resolves once a new supervisor can take lock, which it then gives back. */
const lockFree = (lock) =>
  pollUntil(
    async () => {
      const next = supervise({ lock, busy: "busy", log: `${lock}.probe.log` });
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
    { timeoutMs: 20000, intervalMs: 100, what: `${lock} to be free` },
  );

/** The state letter of process pid in /proc/<pid>/stat. */
const processState = (pid) => readFileSync(`/proc/${pid}/stat`, "utf8").split(" ")[2];

for (const reader of ["stops reading", "closes"]) {
  test(`when the caller of the tool ${reader} its output while the VM writes byte by byte, stdin's end still ends the VM's processes and frees the lock`, { ...linuxOnly, timeout: 60000 }, async () => {
    // A copy of tools/ in its own worktree, so that its preview lock and VM files are not this worktree's.
    const worktree = path.join(work, `reader-${reader.replace(" ", "-")}`);
    cpSync(path.join(repo, "tools"), path.join(worktree, "tools"), { recursive: true });
    mkdirSync(path.join(worktree, "shell"), { recursive: true });
    writeFileSync(path.join(worktree, "shell", "shell.qml"), "");
    const vm = path.join(worktree, "fake-vm");
    const pidFile = path.join(worktree, "vm.pid");
    mkdirSync(path.join(vm, "bin"), { recursive: true });
    // Stands in for the run script: one byte per write, on and on, on stderr, where the supervisor logs too; it sleeps only while a write waits.
    writeFileSync(path.join(vm, "bin", "run-fake-vm"), `#!/bin/sh\necho $$ > ${JSON.stringify(pidFile)}\nwhile :; do printf y >&2; done\n`, { mode: 0o755 });
    const tool = spawn(process.execPath, [path.join(worktree, "tools", "preview.mjs"), "--vm", vm, "--changes-on-stdin"], { cwd: worktree, stdio: ["pipe", "pipe", "pipe"] });
    if (reader === "closes") {
      tool.stdout.destroy();
      tool.stderr.destroy();
    }
    const exited = new Promise((resolve) => tool.once("exit", (code, signal) => resolve(code ?? signal)));
    await pollUntil(() => existsSync(pidFile) && readFileSync(pidFile, "utf8").endsWith("\n"), { timeoutMs: 20000, intervalMs: 20, what: "the VM to start" });
    const pid = Number(readFileSync(pidFile, "utf8"));
    const log = vmLayout(worktree, "preview").log;
    // Under way once its writes wait (the output is a pipe nobody empties) or 4 KiB, more than a pipe takes in one write, has reached a file.
    await pollUntil(() => processState(pid) === "S" || (existsSync(log) && statSync(log).size >= 4096), { timeoutMs: 20000, intervalMs: 20, what: "the VM's writes to be under way" });
    tool.stdin.end();
    await lockFree(vmLayout(worktree, "preview").lock);
    assert.equal(groupAlive(pid), false);
    tool.stdout.destroy();
    tool.stderr.destroy();
    await exited;
  });
}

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
  const freed = await lockFree(lock).catch((error) => error);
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

for (const [mode, run] of [
  ["preview", preview],
  ["selftest", selftest],
]) {
  test(`a ${mode} whose VM exits by itself with a failure writes the last lines of the VM's log to stderr, then why it failed`, { ...linuxOnly, timeout: 60000 }, async (t) => {
    const worktree = path.posix.join(work, `tail-${mode}`);
    mkdirSync(path.join(worktree, "shell"), { recursive: true });
    const vm = path.posix.join(worktree, "fake-vm");
    mkdirSync(path.join(vm, "bin"), { recursive: true });
    const said = Array.from({ length: LOG_TAIL_LINES + 5 }, (_, i) => `vm line ${i}`);
    writeFileSync(path.join(vm, "bin", "run-fake-vm"), `#!/bin/sh\ni=0\nwhile [ $i -lt ${said.length} ]; do echo "vm line $i" >&2; i=$((i + 1)); done\nexit 7\n`, { mode: 0o755 });
    const logged = [];
    const written = [];
    t.mock.method(console, "log", (line) => logged.push(line));
    t.mock.method(process.stderr, "write", (chunk, ...rest) => {
      written.push(String(chunk));
      rest.find((arg) => typeof arg === "function")?.();
      return true;
    });
    const code = await run(vm, worktree, false);
    t.mock.restoreAll();
    assert.equal(code, 1);
    const log = vmLayout(worktree, mode).log;
    assert.ok(logged.includes(`[preview] output of the VM and its supervisor: ${log}`), logged.join("\n"));
    const lines = written.join("").split("\n");
    const heading = lines.indexOf(`[preview] last lines of ${log}:`);
    assert.notEqual(heading, -1, written.join(""));
    const tail = lines.slice(heading + 1, heading + 1 + LOG_TAIL_LINES);
    // The supervisor's own lines come last; before them, the end of what the VM wrote.
    assert.match(tail.at(-1), /^\[vm-supervisor\] process group \d+ is gone; releasing /);
    assert.ok(tail.includes(said.at(-1)), tail.join("\n"));
    assert.ok(!tail.includes(said[0]), tail.join("\n"));
    assert.equal(lines[heading + 1 + LOG_TAIL_LINES], `[preview] ${mode}: FAIL: the VM exited with 7`);
  });
}

test("a failed run reports its own log lines, also when another run has taken the lock and emptied the log before the report is written", { ...linuxOnly, timeout: 60000 }, async () => {
  const worktree = path.join(work, "own-tail");
  cpSync(path.join(repo, "tools"), path.join(worktree, "tools"), { recursive: true });
  mkdirSync(path.join(worktree, "shell"), { recursive: true });
  writeFileSync(path.join(worktree, "shell", "shell.qml"), "");
  const vm = path.join(worktree, "fake-vm");
  const pidFile = path.join(worktree, "vm.pid");
  const go = path.join(worktree, "go");
  assert.equal(spawnSync("mkfifo", [go]).status, 0);
  mkdirSync(path.join(vm, "bin"), { recursive: true });
  // Waits on a fifo until told to fail.
  writeFileSync(path.join(vm, "bin", "run-fake-vm"), `#!/bin/sh\necho $$ > ${JSON.stringify(pidFile)}\nread line < ${JSON.stringify(go)}\necho first-run-marker >&2\nexit 3\n`, { mode: 0o755 });
  const tool = spawn(process.execPath, [path.join(worktree, "tools", "preview.mjs"), "--selftest", "--vm", vm], { cwd: worktree, stdio: ["ignore", "pipe", "pipe"] });
  let stderr = "";
  tool.stderr.on("data", (chunk) => (stderr += chunk));
  tool.stdout.resume();
  const exited = new Promise((resolve) => tool.once("exit", (code, signal) => resolve(code ?? signal)));
  await pollUntil(() => existsSync(pidFile) && readFileSync(pidFile, "utf8").endsWith("\n"), { timeoutMs: 20000, intervalMs: 20, what: "the VM to start" });
  const { lock, log } = vmLayout(worktree, "selftest");
  // The tool takes nothing in until the next run has the lock and has written its own log.
  tool.kill("SIGSTOP");
  try {
    writeFileSync(go, "\n");
    await lockFree(lock);
    const next = supervise({ lock, busy: "busy", log });
    await next.locked();
    await next.start({ argv: ["sh", "-c", "echo second-run-marker >&2"], cwd: worktree, env: {} });
    assert.equal(await next.exited(), 0);
    assert.match(readFileSync(log, "utf8"), /^second-run-marker\n/);
  } finally {
    tool.kill("SIGCONT");
  }
  assert.equal(await exited, 1);
  assert.match(stderr, /^first-run-marker$/m);
  assert.doesNotMatch(stderr, /second-run-marker/);
  assert.match(stderr, /^\[preview\] selftest: FAIL: the VM exited with 3$/m);
});
