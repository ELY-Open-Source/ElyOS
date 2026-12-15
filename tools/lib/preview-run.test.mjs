import assert from "node:assert/strict";
import { spawn, spawnSync } from "node:child_process";
import { chmodSync, cpSync, existsSync, mkdirSync, readdirSync, readFileSync, readlinkSync, rmSync, statfsSync, symlinkSync, writeFileSync } from "node:fs";
import path from "node:path";
import { PassThrough } from "node:stream";
import { after, test } from "node:test";
import { fileURLToPath, pathToFileURL } from "node:url";
import { pollUntil } from "./poll.mjs";
import { replaceOnce, vmLayout } from "./preview.mjs";
import * as R from "./preview-run.mjs";

const { buildSystem, copySnapshot, GuestSync, preview, SystemSwitch, selftest } = R;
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

/** Files of a stand-in worktree that a rebuild's snapshot holds: tracked or not, as lock/ of a task not yet committed. */
const SNAPSHOT_FILES = ["flake.nix", "flake.lock", "modules/sub/file.nix", "hosts/vm/default.nix", "design/tokens.json", "lock/lock.nix", "shell/shell.qml", "docs/notes.md"];
/** Files it leaves out: under .git and KEPT_OUT. */
const LEFT_OUT_FILES = [".git/HEAD", ".cache/scratch", ".env/wsl/disk", ".cindy-worktrees/other/flake.nix", ".vm/old/disk.qcow2"];

/** A stand-in worktree, each file holding its own path. */
function fakeWorktree(worktree) {
  for (const file of [...SNAPSHOT_FILES, ...LEFT_OUT_FILES]) {
    mkdirSync(path.dirname(path.join(worktree, file)), { recursive: true });
    writeFileSync(path.join(worktree, file), `${file}\n`);
  }
}

/** Every file under dir, as sorted / paths relative to it. */
function filesUnder(dir) {
  return readdirSync(dir, { recursive: true, withFileTypes: true })
    .filter((entry) => entry.isFile())
    .map((entry) => path.posix.relative(dir, path.posix.join(entry.parentPath, entry.name)))
    .sort();
}

test("a rebuild's snapshot holds every file of the worktree, untracked ones too, and nothing under .git or KEPT_OUT", linuxOnly, () => {
  const worktree = path.posix.join(work, "snapshot");
  fakeWorktree(worktree);
  const snapshot = path.posix.join(worktree, ".vm", "preview", "flake");
  mkdirSync(snapshot, { recursive: true });
  writeFileSync(path.join(snapshot, "stale"), "from the last rebuild\n");
  // As result after the store path it names was collected; links are copied as links.
  const links = { result: "/nix/store/00000000000000000000000000000000-collected", "docs/latest": "notes.md" };
  for (const [link, target] of Object.entries(links)) symlinkSync(target, path.join(worktree, link));
  copySnapshot(worktree, snapshot);
  assert.deepEqual(filesUnder(snapshot), [...SNAPSHOT_FILES].sort());
  for (const file of SNAPSHOT_FILES) assert.equal(readFileSync(path.join(snapshot, file), "utf8"), `${file}\n`);
  for (const [link, target] of Object.entries(links)) assert.equal(readlinkSync(path.join(snapshot, link)), target);
});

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
      fakeWorktree(worktree);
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
      assert.ok(failed[0].endsWith(`; see ${vmLayout(worktree, mode).log}\n`), failed[0]);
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

/** "busy" while another holds lock, else "free" after taking and giving it back. */
async function lockState(lock) {
  const probe = supervise({ lock, busy: "busy", log: `${lock}.probe.log` });
  try {
    await probe.locked();
  } catch (error) {
    if (error.message !== "busy") throw error;
    return "busy";
  }
  probe.stop();
  await probe.finished();
  return "free";
}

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
    // Under way once its writes wait (the output is a pipe nobody empties) or the run of its bytes that ends the log grew between two looks, however slowly the log's disk takes writes.
    let written = 0;
    await pollUntil(
      () => {
        if (processState(pid) === "S") return true;
        const run = existsSync(log) ? /y*$/.exec(readFileSync(log, "latin1"))[0].length : 0;
        const grew = written > 0 && run > written;
        written = run;
        return grew;
      },
      { timeoutMs: 20000, intervalMs: 20, what: "the VM's writes to be under way" },
    );
    tool.stdin.end();
    await lockFree(vmLayout(worktree, "preview").lock);
    assert.equal(groupAlive(pid), false);
    tool.stdout.destroy();
    tool.stderr.destroy();
    await exited;
  });
}

/** A fake VM build beside worktree, outside its snapshot, whose run script runs body. */
function fakeVm(worktree, body) {
  const vm = `${worktree}-vm`;
  mkdirSync(path.join(vm, "bin"), { recursive: true });
  writeFileSync(path.join(vm, "bin", "run-fake-vm"), `#!/bin/sh\n${body}\n`, { mode: 0o755 });
  return vm;
}

const fsWatchers = () => process.getActiveResourcesInfo().filter((name) => name === "FSEventWrap").length;

test("a preview that cannot watch a directory of the worktree fails and leaves no watcher open", { ...linuxOnly, timeout: 60000 }, async (t) => {
  const worktree = path.posix.join(work, "unreadable");
  fakeWorktree(worktree);
  const vm = fakeVm(worktree, "exec sleep 1000");
  const unreadable = path.join(worktree, "docs");
  chmodSync(unreadable, 0o000);
  t.after(() => chmodSync(unreadable, 0o755));
  const open = fsWatchers();
  const written = [];
  t.mock.method(console, "log", () => {});
  t.mock.method(process.stderr, "write", (chunk, ...rest) => {
    written.push(String(chunk));
    rest.find((arg) => typeof arg === "function")?.();
    return true;
  });
  const code = await preview(vm, worktree, false);
  t.mock.restoreAll();
  assert.equal(code, 1);
  assert.match(written.join(""), /^\[preview\] preview: FAIL: .*EACCES.*docs/);
  assert.equal(fsWatchers(), open);
  await lockFree(vmLayout(worktree, "preview").lock);
});

/**
 * Watches a worktree of modules/sub/file.nix in dir/worktree with watchWorktree, waits until a file saved in replaced is
 * reported, moves replaced away, makes it anew, removes the old one, and saves replaced/after.nix; prints {seen} with
 * what was reported, or {failed} when a change it waits for is not reported within 10 s.
 */
const WATCH_SCENARIO = `import { mkdirSync, renameSync, rmSync, writeFileSync } from "node:fs";
import path from "node:path";
const [lib, dir, replacedRel] = process.argv.slice(2);
const { watchWorktree } = await import(lib);
const { pollUntil } = await import(new URL("./poll.mjs", lib));
const worktree = path.join(dir, "worktree");
mkdirSync(path.join(worktree, "modules", "sub"), { recursive: true });
writeFileSync(path.join(worktree, "modules", "sub", "file.nix"), "{ }\\n");
const seen = [];
const close = watchWorktree(worktree, { shell: () => {}, config: (rel) => seen.push(rel), error: (error) => seen.push("error: " + error.message) });
const reported = (what, done) => pollUntil(done, { timeoutMs: 10000, intervalMs: 20, what });
const replaced = path.join(worktree, replacedRel);
try {
  // fs.watch watches a tree's subdirectories only some time after it returns.
  writeFileSync(path.join(replaced, "before.nix"), "{ }\\n");
  await reported("a change of " + replacedRel + "/before.nix", () => seen.includes(replacedRel + "/before.nix"));
  renameSync(replaced, replaced + "-old");
  mkdirSync(replaced);
  rmSync(replaced + "-old", { recursive: true });
  // Moved away, then made: watched again once that is reported.
  await reported("two changes of " + replacedRel, () => seen.filter((rel) => rel === replacedRel).length >= 2);
  writeFileSync(path.join(replaced, "after.nix"), "{ }\\n");
  await reported("a change of " + replacedRel + "/after.nix", () => seen.includes(replacedRel + "/after.nix"));
  console.log(JSON.stringify({ seen }));
} catch (error) {
  console.log(JSON.stringify({ failed: error.message + "; reported: " + seen.join(", ") }));
} finally {
  close();
}
`;
/** 9p, which carries Windows drives into WSL: inotify reports no change on it. */
const V9FS_MAGIC = 0x01021997;

/**
 * Runs WATCH_SCENARIO for replaced in a process of its own and returns what it printed. Where work is on 9p, it runs in a
 * user and mount namespace of its own, with a tmpfs, in memory only, over its directory; unshare(1) failing fails it.
 */
async function watchScenario(replaced) {
  const dir = path.join(work, `watch-${replaced.replace("/", "-")}`);
  mkdirSync(dir, { recursive: true });
  const script = path.join(work, "watch-scenario.mjs");
  writeFileSync(script, WATCH_SCENARIO);
  const argv = [process.execPath, script, pathToFileURL(path.join(repo, "tools", "lib", "preview-run.mjs")).href, dir, replaced];
  const onNinePee = statfsSync(work).type === V9FS_MAGIC;
  const [command, ...args] = onNinePee ? ["unshare", "--user", "--map-root-user", "--mount", "sh", "-c", 'mount -t tmpfs ely-watch "$1" && shift && exec "$@"', "sh", dir, ...argv] : argv;
  const child = spawn(command, args, { stdio: ["ignore", "pipe", "pipe"] });
  let stdout = "";
  let stderr = "";
  child.stdout.on("data", (chunk) => (stdout += chunk));
  child.stderr.on("data", (chunk) => (stderr += chunk));
  const code = await new Promise((resolve, reject) => {
    child.once("error", reject);
    child.once("close", (status, signal) => resolve(status ?? signal));
  });
  assert.equal(code, 0, `${onNinePee ? "unshare with a tmpfs over " : ""}${dir}: the watch scenario exited with ${code}: ${stderr}`);
  return JSON.parse(stdout);
}

test("after modules/ of the worktree is moved away and made anew, saving a new file in it is reported", { ...linuxOnly, timeout: 60000 }, async () => {
  const { seen, failed } = await watchScenario("modules");
  assert.equal(failed, undefined);
  assert.deepEqual(
    seen.filter((rel) => rel.startsWith("error")),
    [],
  );
});

test(
  "after modules/sub/ is moved away and made anew, saving a new file in it is reported",
  { ...linuxOnly, timeout: 60000, todo: "Node's recursive fs.watch on Linux keeps the watcher of a subdirectory replaced before it handled the events, which watches the old one" },
  async () => {
    const { seen, failed } = await watchScenario("modules/sub");
    assert.equal(failed, undefined);
    assert.deepEqual(
      seen.filter((rel) => rel.startsWith("error")),
      [],
    );
  },
);

test("stopping a preview while it rebuilds stops taking changes at once, ends the rebuild's whole process group, SIGKILL for what ignores SIGTERM, and keeps the lock until that group is gone", { ...linuxOnly, timeout: 60000 }, async (t) => {
  const worktree = path.posix.join(work, "stop-rebuild");
  fakeWorktree(worktree);
  const vm = fakeVm(worktree, "exec sleep 1000");
  const pids = path.join(work, "stop-rebuild-nix.pids");
  const runs = path.join(work, "stop-rebuild-nix.runs");
  // Ignores SIGTERM, as does the helper it starts in its process group.
  const nix = fakeNix("stubborn", `echo run >> ${JSON.stringify(runs)}; trap '' TERM; sleep 1000 & echo $$ $! > ${JSON.stringify(pids)}; wait`);
  const logged = [];
  const watching = Promise.withResolvers();
  t.mock.method(console, "log", (line) => {
    logged.push(line);
    if (line.startsWith("[preview] changes under ")) watching.resolve();
  });
  t.mock.method(process.stderr, "write", (chunk, ...rest) => {
    logged.push(String(chunk));
    rest.find((arg) => typeof arg === "function")?.();
    return true;
  });
  // Changes arrive on stdin as the Windows side sends them: inotify in WSL sees no change to a Windows drive, where this test may run.
  const stdin = new PassThrough();
  // Not t.mock.property: reading the real process.stdin to restore it would open fd 0, which keeps this process alive.
  const realStdin = Object.getOwnPropertyDescriptor(process, "stdin");
  Object.defineProperty(process, "stdin", { value: stdin, configurable: true });
  t.after(() => Object.defineProperty(process, "stdin", realStdin));
  const lock = vmLayout(worktree, "preview").lock;
  const ended = preview(vm, worktree, true, { rebuild: { command: [nix] }, timeouts: { termTimeoutMs: 2000, killTimeoutMs: 10000 } });
  await watching.promise;
  stdin.write("config modules/sub/file.nix\n");
  await pollUntil(() => existsSync(pids) && readFileSync(pids, "utf8").endsWith("\n"), { timeoutMs: 20000, intervalMs: 20, what: "the rebuild to start" });
  const pgid = Number(readFileSync(pids, "utf8").split(" ")[0]);

  process.emit("SIGHUP");
  const during = { readingStdin: stdin.listenerCount("data") > 0, group: groupAlive(pgid), lock: await lockState(lock) };
  stdin.write("config design/tokens.json\n");
  const code = await ended;
  t.mock.restoreAll();
  assert.deepEqual(during, { readingStdin: false, group: true, lock: "busy" }, logged.join("\n"));
  assert.equal(code, 1);
  assert.equal(groupAlive(pgid), false);
  assert.equal(readFileSync(runs, "utf8"), "run\n");
  await lockFree(lock);
});

test("killing the tool outright while it rebuilds leaves the lock held until the rebuild's whole process group is gone, SIGKILL for what ignores SIGTERM", { ...linuxOnly, timeout: 120000 }, async () => {
  // The real entry in a worktree of its own, with nix on PATH a stand-in.
  const worktree = path.posix.join(work, "killed-rebuild");
  fakeWorktree(worktree);
  cpSync(path.join(repo, "tools"), path.join(worktree, "tools"), { recursive: true });
  const vm = fakeVm(worktree, "exec sleep 1000");
  const pids = path.join(work, "killed-rebuild-nix.pids");
  const bin = path.join(work, "killed-rebuild-bin");
  mkdirSync(bin, { recursive: true });
  // Ignores SIGTERM, as does the helper it starts in its process group.
  writeFileSync(path.join(bin, "nix"), `#!/bin/sh\ntrap '' TERM; sleep 1000 & echo $$ $! > ${JSON.stringify(pids)}; wait\n`, { mode: 0o755 });
  const tool = spawn(process.execPath, [path.join(worktree, "tools", "preview.mjs"), "--vm", vm, "--changes-on-stdin"], {
    cwd: worktree,
    stdio: ["pipe", "pipe", "pipe"],
    env: { ...process.env, PATH: `${bin}:${process.env.PATH}` },
  });
  let output = "";
  for (const stream of [tool.stdout, tool.stderr]) stream.on("data", (chunk) => (output += chunk));
  const exited = new Promise((resolve) => tool.once("exit", resolve));
  await pollUntil(() => output.includes("[preview] changes under "), { timeoutMs: 20000, intervalMs: 20, what: "the preview to take changes" });
  tool.stdin.write("config modules/sub/file.nix\n");
  await pollUntil(() => existsSync(pids) && readFileSync(pids, "utf8").endsWith("\n"), { timeoutMs: 20000, intervalMs: 20, what: "the rebuild to start" });
  const [pgid, helper] = readFileSync(pids, "utf8").trim().split(" ").map(Number);

  tool.kill("SIGKILL");
  await exited;
  const lock = vmLayout(worktree, "preview").lock;
  const during = { group: groupAlive(pgid), lock: await lockState(lock) };
  assert.deepEqual(during, { group: true, lock: "busy" }, output);
  await pollUntil(async () => (await lockState(lock)) === "free", { timeoutMs: 60000, intervalMs: 200, what: `${lock} to be free` });
  assert.equal(groupAlive(pgid), false);
  assert.throws(() => process.kill(helper, 0), { code: "ESRCH" });
});

test("when the VM has exited with 0 and the rebuild's processes outlive SIGKILL, the tool exits non-zero with a FAIL line, and the lock stays held until they are gone", { ...linuxOnly, timeout: 150000 }, async () => {
  const worktree = path.posix.join(work, "late-stuck");
  fakeWorktree(worktree);
  cpSync(path.join(repo, "tools"), path.join(worktree, "tools"), { recursive: true });
  const gate = path.join(work, "late-stuck.gate");
  const pids = path.join(work, "late-stuck-nix.pid");
  writeFileSync(gate, "");
  // The copy's supervisor finds the rebuild's process group alive while the gate exists, as for processes SIGKILL cannot end.
  const supervisor = path.join(worktree, "tools", "lib", "vm-supervisor.mjs");
  const entry = "if (process.argv[1] === SUPERVISOR) await runSupervisor(JSON.parse(process.argv[2]));";
  const gated = `const fs = await import("node:fs");
const stuck = (pid) => fs.existsSync(${JSON.stringify(gate)}) && fs.existsSync(${JSON.stringify(pids)}) && -pid === Number(fs.readFileSync(${JSON.stringify(pids)}, "utf8"));
if (process.argv[1] === SUPERVISOR) await runSupervisor(JSON.parse(process.argv[2]), { kill: (pid, signal) => (signal === 0 && stuck(pid) ? true : process.kill(pid, signal)) });`;
  writeFileSync(supervisor, replaceOnce(readFileSync(supervisor, "utf8"), entry, gated, supervisor));
  const fifo = path.join(work, "late-stuck.vm-exit");
  assert.equal(spawnSync("mkfifo", [fifo]).status, 0);
  // Exits with 0 once the test writes to the fifo.
  const vm = fakeVm(worktree, `read line < ${JSON.stringify(fifo)}\nexit 0`);
  const bin = path.join(work, "late-stuck-bin");
  mkdirSync(bin, { recursive: true });
  writeFileSync(path.join(bin, "nix"), `#!/bin/sh\necho $$ > ${JSON.stringify(pids)}\nexec sleep 1000\n`, { mode: 0o755 });
  const tool = spawn(process.execPath, [path.join(worktree, "tools", "preview.mjs"), "--vm", vm, "--changes-on-stdin"], {
    cwd: worktree,
    stdio: ["pipe", "pipe", "pipe"],
    env: { ...process.env, PATH: `${bin}:${process.env.PATH}` },
  });
  let stdout = "";
  let stderr = "";
  tool.stdout.on("data", (chunk) => (stdout += chunk));
  tool.stderr.on("data", (chunk) => (stderr += chunk));
  const exited = new Promise((resolve) => tool.once("exit", (code, signal) => resolve(code ?? signal)));
  await pollUntil(() => stdout.includes("[preview] changes under "), { timeoutMs: 20000, intervalMs: 20, what: "the preview to take changes" });
  tool.stdin.write("config modules/sub/file.nix\n");
  await pollUntil(() => existsSync(pids) && readFileSync(pids, "utf8").endsWith("\n"), { timeoutMs: 20000, intervalMs: 20, what: "the rebuild to start" });

  writeFileSync(fifo, "exit\n");
  const code = await exited;
  const lock = vmLayout(worktree, "preview").lock;
  const ended = { code, lock: await lockState(lock) };
  assert.deepEqual(ended, { code: 1, lock: "busy" }, `${stdout}\n${stderr}`);
  assert.match(stderr, new RegExp(`^\\[preview\\] preview: FAIL: .*after SIGKILL.*; see ${vmLayout(worktree, "preview").log}\\n$`));

  rmSync(gate);
  await lockFree(lock);
});

test("a rebuild the supervisor cannot start, as its output file is a directory, fails the preview with a FAIL line even after the VM exited with 0", { ...linuxOnly, timeout: 60000 }, async () => {
  const worktree = path.posix.join(work, "rebuild-eisdir");
  fakeWorktree(worktree);
  cpSync(path.join(repo, "tools"), path.join(worktree, "tools"), { recursive: true });
  const layout = vmLayout(worktree, "preview");
  mkdirSync(layout.rebuildStderr, { recursive: true });
  const fifo = path.join(work, "rebuild-eisdir.vm-exit");
  assert.equal(spawnSync("mkfifo", [fifo]).status, 0);
  // Exits with 0 once the test writes to the fifo.
  const vm = fakeVm(worktree, `read line < ${JSON.stringify(fifo)}\nexit 0`);
  const tool = spawn(process.execPath, [path.join(worktree, "tools", "preview.mjs"), "--vm", vm, "--changes-on-stdin"], { cwd: worktree, stdio: ["pipe", "pipe", "pipe"] });
  let stdout = "";
  let stderr = "";
  tool.stdout.on("data", (chunk) => (stdout += chunk));
  tool.stderr.on("data", (chunk) => (stderr += chunk));
  const exited = new Promise((resolve) => tool.once("exit", (code, signal) => resolve(code ?? signal)));
  await pollUntil(() => stdout.includes("[preview] changes under "), { timeoutMs: 20000, intervalMs: 20, what: "the preview to take changes" });
  tool.stdin.write("config modules/sub/file.nix\n");
  await pollUntil(() => stderr.includes("rebuilding the system failed"), { timeoutMs: 20000, intervalMs: 20, what: "the rebuild's failure to be shown" });

  writeFileSync(fifo, "exit\n");
  assert.equal(await exited, 1, `${stdout}\n${stderr}`);
  assert.match(stderr, new RegExp(`\\n\\[preview\\] preview: FAIL: .*EISDIR.*rebuild\\.stderr.*; see ${layout.log}\\n$`));
  await lockFree(layout.lock);
});

test("a failure before the VM starts frees the lock before its report is written, also while stderr takes nothing", { ...linuxOnly, timeout: 60000 }, async (t) => {
  const worktree = path.posix.join(work, "slow-report");
  fakeWorktree(worktree);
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
  assert.equal(written.join(""), `[preview] preview: FAIL: injected failure: no space left on device; see ${vmLayout(worktree, "preview").log}\n`);
});

for (const [mode, run] of [
  ["preview", preview],
  ["selftest", selftest],
]) {
  test(`a ${mode} whose VM exits by itself with a failure writes why to stderr, with where the VM's output is`, { ...linuxOnly, timeout: 60000 }, async (t) => {
    const worktree = path.posix.join(work, `exits-${mode}`);
    fakeWorktree(worktree);
    const vm = fakeVm(worktree, "echo vm-said-this >&2\nexit 7");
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
    assert.equal(written.join(""), `[preview] ${mode}: FAIL: the VM exited with 7; see ${log}\n`);
    assert.match(readFileSync(log, "utf8"), /^vm-said-this\n/);
    if (mode === "selftest") {
      // The self-test edits and rebuilds only this copy, inside the directory each self-test recreates; the worktree's own files stay as they are.
      const copy = vmLayout(worktree, mode).flakeCopy;
      assert.equal(copy.startsWith(`${vmLayout(worktree, mode).dir}/`), true);
      assert.deepEqual(filesUnder(copy), [...SNAPSHOT_FILES].sort());
      for (const file of [...SNAPSHOT_FILES, ...LEFT_OUT_FILES]) assert.equal(readFileSync(path.join(worktree, file), "utf8"), `${file}\n`);
    }
  });
}

/** Writes a stand-in for nix that runs body as a shell script, and returns its path. */
function fakeNix(name, body) {
  const file = path.join(work, "nix", name);
  mkdirSync(path.dirname(file), { recursive: true });
  writeFileSync(file, `#!/bin/sh\n${body}\n`, { mode: 0o755 });
  return file;
}

/** A supervisor with a lock of its own and a stand-in VM running, which runs rebuilds into output; stopped after the test. */
async function rebuilder(t, name, timeouts = {}) {
  const lock = path.join(work, `${name}.lock`);
  const run = supervise({ lock, busy: "busy", log: `${lock}.log`, ...timeouts });
  t.after(async () => {
    run.stop();
    await run.finished();
  });
  await run.locked();
  await run.start({ argv: ["sleep", "1000"], cwd: work, env: {} });
  return { run, output: { stdout: path.join(work, `${name}.stdout`), stderr: path.join(work, `${name}.stderr`) } };
}

test("a rebuild reports the store path the build printed, and asks for the preview's system of the flake copy", linuxOnly, async (t) => {
  const args = path.join(work, "nix-args");
  const command = fakeNix("ok", `${String.raw`printf '%s\n' "$@"`} > ${JSON.stringify(args)}; echo "building..." >&2; echo /nix/store/abc-nixos-system; echo /nix/store/abc-closure-info`);
  const { result } = buildSystem({ ...(await rebuilder(t, "ok")), flake: "/w/.vm/preview/flake", prepare: () => {}, command: [command] });
  assert.deepEqual(await result, { ok: true, path: "/nix/store/abc-nixos-system", registration: "/nix/store/abc-closure-info" });
  assert.deepEqual(readFileSync(args, "utf8").split("\n").filter(Boolean), [
    "build",
    "--no-link",
    "--print-out-paths",
    "--no-update-lock-file",
    "path:/w/.vm/preview/flake#nixosConfigurations.preview.config.system.build.toplevel",
    "path:/w/.vm/preview/flake#nixosConfigurations.preview.config.system.build.elyPreviewRegistration",
  ]);
});

test("a failed rebuild keeps only a bounded tail of nix's output, however much it printed, and says how nix ended", linuxOnly, async (t) => {
  // 1 MiB of numbered lines on stderr, then the error, as a long build log ends.
  const command = fakeNix("fails", `i=0; while [ $i -lt 20000 ]; do echo "line $i of a long build log ................................"; i=$((i + 1)); done >&2; echo "error: syntax error, unexpected ','" >&2; exit 1`);
  const { result } = buildSystem({ ...(await rebuilder(t, "fails")), flake: "/w/flake", prepare: () => {}, command: [command] });
  const failed = await result;
  assert.equal(failed.ok, false);
  assert.equal(failed.lines.at(-1), `${command} build exited with 1`);
  assert.equal(failed.lines.at(-2), "error: syntax error, unexpected ','");
  assert.ok(failed.lines.length <= 61, String(failed.lines.length));
  assert.ok(Buffer.byteLength(failed.lines.join("\n")) <= 16384 + 200);
  assert.match(failed.lines[0], /^line \d+ of a long build log/);
});

test("a rebuild that exits 0 without printing the system and its registration as two store paths is a failure; so is one whose preparation fails, which then runs nothing", linuxOnly, async (t) => {
  const quiet = fakeNix("quiet", "echo not a path");
  const rebuilds = await rebuilder(t, "quiet");
  const odd = await buildSystem({ ...rebuilds, flake: "/w/flake", prepare: () => {}, command: [quiet] }).result;
  assert.deepEqual(odd, { ok: false, lines: [`${quiet} build exited with 0 and printed ${JSON.stringify("not a path\n")}`] });
  const single = fakeNix("single", "echo /nix/store/abc-nixos-system");
  const one = await buildSystem({ ...(await rebuilder(t, "single")), flake: "/w/flake", prepare: () => {}, command: [single] }).result;
  assert.deepEqual(one, { ok: false, lines: [`${single} build exited with 0 and printed ${JSON.stringify("/nix/store/abc-nixos-system\n")}`] });
  const ran = path.join(work, "ran");
  const never = fakeNix("never", `touch ${JSON.stringify(ran)}`);
  const unprepared = await buildSystem({
    ...rebuilds,
    flake: "/w/flake",
    prepare: () => {
      throw new Error("injected ENOSPC");
    },
    command: [never],
  }).result;
  assert.deepEqual(unprepared, { ok: false, lines: ["preparing /w/flake: injected ENOSPC"] });
  assert.equal(existsSync(ran), false);
});

test("cancelling a rebuild ends its whole process group, with SIGKILL for what ignores SIGTERM, before cancel() and its result resolve", linuxOnly, async (t) => {
  const pidFile = path.join(work, "stubborn-nix.pid");
  // Ignores SIGTERM, as does the helper it starts in its process group.
  const command = fakeNix("stubborn-cancel", `trap '' TERM; sleep 1000 & echo $$ $! > ${JSON.stringify(pidFile)}; wait`);
  const build = buildSystem({ ...(await rebuilder(t, "cancel", { termTimeoutMs: 300, killTimeoutMs: 10000 })), flake: "/w/flake", prepare: () => {}, command: [command] });
  await pollUntil(() => existsSync(pidFile) && readFileSync(pidFile, "utf8").endsWith("\n"), { timeoutMs: 10000, intervalMs: 20, what: "the fake nix to start" });
  const [pgid, helper] = readFileSync(pidFile, "utf8").trim().split(" ").map(Number);
  assert.deepEqual(await build.cancel(), { ok: false, lines: [`${command} build exited with signal SIGKILL`] });
  assert.equal(groupAlive(pgid), false);
  assert.throws(() => process.kill(helper, 0), { code: "ESRCH" });
});

test("a rebuild's result waits until no process of its group is left, also those its nix left behind", linuxOnly, async (t) => {
  const pidFile = path.join(work, "leaving-nix.pid");
  const command = fakeNix("leaves-helper", `sleep 1000 </dev/null >/dev/null 2>&1 & echo $! > ${JSON.stringify(pidFile)}; echo /nix/store/abc-nixos-system; echo /nix/store/abc-closure-info`);
  const result = await buildSystem({ ...(await rebuilder(t, "leaves", { termTimeoutMs: 2000, killTimeoutMs: 10000 })), flake: "/w/flake", prepare: () => {}, command: [command] }).result;
  assert.deepEqual(result, { ok: true, path: "/nix/store/abc-nixos-system", registration: "/nix/store/abc-closure-info" });
  assert.throws(() => process.kill(Number(readFileSync(pidFile, "utf8")), 0), { code: "ESRCH" });
});

const ok = (stdout = "") => ({ code: 0, stdout, stderr: "" });

/** What the stand-in guest's system at path toplevel holds: its Hyprland config, ely-shell's QML module and Quickshell. */
const systemOf = (toplevel) => ({ config: `${toplevel}-hyprland.lua`, qml: `${toplevel}-qml`, quickshell: `${toplevel}-quickshell/bin/quickshell` });

/** A Quickshell process of the guest's user as the guest's process list shows it. */
const shellProcess = (pid, toplevel, args, signature = "sig-0") => ({
  pid,
  argv: [systemOf(toplevel).quickshell, ...args],
  env: { QS_CONFIG_PATH: "/etc/ely/shell", HYPRLAND_INSTANCE_SIGNATURE: signature, QML_IMPORT_PATH: `${systemOf(toplevel).qml}:/run/current-system/sw/lib/qt-6/qml` },
});

/**
 * A guest agent over a stand-in guest: the system it runs, the config Hyprland instance 0 ("sig-0") has loaded, and the
 * Quickshell processes of its user. It answers each command the system switch sends by its text, records what ran, and
 * fails the commands named in failOnce once each.
 */
function fakeGuest(current, failOnce = []) {
  const guest = { broken: null, ran: [], registered: [], current, loaded: systemOf(current).config, failOnce: [...failOnce], nextPid: 200 };
  guest.processes = [
    shellProcess(100, current, []),
    // The lock screen of T14c: a Quickshell of the same user and session with its own config root.
    shellProcess(101, current, ["--path", "/etc/ely/lock"]),
    shellProcess(102, current, ["--path=/etc/ely/lock", "-n"]),
    // The main shell of another Hyprland instance, and an IPC client of this one.
    shellProcess(103, current, [], "sig-1"),
    shellProcess(104, current, ["ipc", "call", "lock", "lock"]),
  ];
  const fails = (name) => {
    const index = guest.failOnce.indexOf(name);
    if (index >= 0) guest.failOnce.splice(index, 1);
    return index >= 0;
  };
  guest.exec = async (argv) => {
    const command = argv.at(-1);
    guest.ran.push(command);
    if (command.includes("base64")) {
      const b64 = (text) => Buffer.from(text).toString("base64");
      return ok(guest.processes.map((p) => `${p.pid}\t/nix/store/q/bin/.quickshell-wrapped\t${b64(`${p.argv.join("\0")}\0`)}\t${b64(Object.entries(p.env).map(([k, v]) => `${k}=${v}\0`).join(""))}\n`).join(""));
    }
    if (command.includes("readlink -f /run/current-system")) return ok(`${guest.current}\n`);
    const loading = /nix-store --load-db < '(\/nix\/store\/[^']+)\/registration'/.exec(command);
    if (loading) {
      guest.registered.push(loading[1]);
      return ok();
    }
    const switching = /'(\/nix\/store\/[^']+)\/bin\/switch-to-configuration' test/.exec(command);
    if (switching) {
      if (fails("switch")) return { code: 4, stdout: "activation script failed\n", stderr: "" };
      // As NixOS's activation does when a step fails: /run/current-system is updated, and the exit code is not 0.
      if (fails("activation")) {
        guest.current = switching[1];
        return { code: 4, stdout: "warning: the following units failed: ely-example.service\n", stderr: "" };
      }
      guest.current = switching[1];
      return ok();
    }
    if (command.includes("readlink -f /home/ely/.config/hypr/hyprland.lua")) return ok(`${systemOf(guest.current).config}\n`);
    if (command.includes(" repl ")) return ok(`${guest.loaded ?? "nil"}\n`);
    if (command.includes(" reload")) {
      if (fails("reload")) return { code: 1, stdout: "couldn't connect to the Hyprland socket\n", stderr: "" };
      guest.loaded = null;
      return ok("ok\n");
    }
    if (command.includes("configerrors")) return ok('[\n\t""\n]\n');
    const marking = /ely_preview_config = "([^"]+)"/.exec(command);
    if (marking) {
      guest.loaded = marking[1];
      return ok("ok\n");
    }
    const reading = /cat '([^']+)\/sw\/bin\/ely-shell'/.exec(command);
    if (reading) {
      const { qml, quickshell } = systemOf(reading[1]);
      return ok(`#!/nix/store/b-bash/bin/bash\nexport QML_IMPORT_PATH=${qml}\${QML_IMPORT_PATH:+:$QML_IMPORT_PATH}\nexec ${quickshell} "$@"\n`);
    }
    if (command.includes("instances")) return ok(JSON.stringify([{ instance: "sig-0" }, { instance: "sig-1" }]));
    const killing = /kill -TERM ([\d ]+)/.exec(command);
    if (killing) {
      const pids = killing[1].trim().split(" ").map(Number);
      guest.processes = guest.processes.filter((p) => !pids.includes(p.pid));
      return ok();
    }
    if (command.includes("dispatch")) {
      guest.processes.push(shellProcess(guest.nextPid++, guest.current, []));
      return ok("ok\n");
    }
    throw new Error(`the stand-in guest does not know ${command}`);
  };
  return guest;
}

/** Commands that change the guest: registering and activating a system, reloading Hyprland, marking what it loaded, and ending or starting a shell. */
const changes = (guest) => guest.ran.filter((command) => /load-db|switch-to-configuration| reload|ely_preview_config = |kill -TERM|dispatch/.test(command));

/** Whether the stand-in guest is where a switch to toplevel ends: on toplevel, Hyprland on its config, and one main shell of this instance from it. */
function reached(guest, toplevel) {
  const mains = guest.processes.filter((p) => p.argv.length === 1 && p.env.HYPRLAND_INSTANCE_SIGNATURE === "sig-0");
  return guest.current === toplevel && guest.loaded === systemOf(toplevel).config && mains.length === 1 && mains[0].argv[0] === systemOf(toplevel).quickshell && mains[0].env.QML_IMPORT_PATH.startsWith(`${systemOf(toplevel).qml}:`);
}

test("a switch activates the system, reloads Hyprland and restarts this instance's main shell only, leaving the lock screen and other Quickshell processes running", async () => {
  const errors = [];
  const systems = new SystemSwitch(new AbortController().signal, (error) => errors.push(error.message), (error) => errors.push(`fatal: ${error.message}`));
  systems.built("/nix/store/a-system", "/nix/store/a-system-registration");
  systems.built("/nix/store/b-system", "/nix/store/b-system-registration");
  const guest = fakeGuest("/nix/store/old-system");
  systems.attach(guest);
  await systems.idle();
  assert.deepEqual(errors, []);
  assert.equal(reached(guest, "/nix/store/b-system"), true, JSON.stringify(guest, null, 1));
  assert.deepEqual(
    guest.processes.map((p) => p.pid),
    [101, 102, 103, 104, 200],
  );
  const done = changes(guest);
  assert.equal(done.length, 6, done.join("\n"));
  for (const [index, part] of ["nix-store --load-db < '/nix/store/b-system-registration/registration'", "'/nix/store/b-system/bin/switch-to-configuration' test", " reload", 'ely_preview_config = "/nix/store/b-system-hyprland.lua"', "kill -TERM 100", "dispatch"].entries()) {
    assert.ok(done[index].includes(part), `${part} in ${done[index]}`);
  }
  assert.match(done[4], /kill -TERM 100(?! *\d)/);
  assert.deepEqual(guest.registered, ["/nix/store/b-system-registration"]);

  guest.ran.length = 0;
  systems.built("/nix/store/b-system", "/nix/store/b-system-registration");
  await systems.idle();
  assert.deepEqual(changes(guest), [], "the guest is already there");
  assert.deepEqual(errors, []);
});

test("a switch that failed part way, after activating the system, finishes the rest when the same system is built again", async () => {
  const errors = [];
  const systems = new SystemSwitch(new AbortController().signal, (error) => errors.push(error.message), (error) => errors.push(`fatal: ${error.message}`));
  const guest = fakeGuest("/nix/store/old-system", ["reload"]);
  systems.attach(guest);
  systems.built("/nix/store/new-system", "/nix/store/new-system-registration");
  await systems.idle();
  assert.equal(errors.length, 1);
  assert.match(errors[0], /^switching the VM to \/nix\/store\/new-system failed: hyprctl reload exited with 1 in the guest: couldn't connect/);
  assert.equal(guest.current, "/nix/store/new-system");
  assert.equal(reached(guest, "/nix/store/new-system"), false);

  guest.ran.length = 0;
  systems.built("/nix/store/new-system", "/nix/store/new-system-registration");
  await systems.idle();
  assert.equal(errors.length, 1, errors.join("\n"));
  assert.equal(reached(guest, "/nix/store/new-system"), true, JSON.stringify(guest, null, 1));
  const done = changes(guest);
  assert.equal(
    done.some((command) => command.includes("switch-to-configuration")),
    false,
  );
  assert.equal(done.length, 4, done.join("\n"));
});

test("an activation that updated /run/current-system but failed is not taken as done: the same system built again is activated again", async (t) => {
  const logged = [];
  t.mock.method(console, "log", (line) => logged.push(line));
  const errors = [];
  const systems = new SystemSwitch(new AbortController().signal, (error) => errors.push(error.message), (error) => errors.push(`fatal: ${error.message}`));
  const guest = fakeGuest("/nix/store/old-system", ["activation"]);
  systems.attach(guest);
  systems.built("/nix/store/new-system", "/nix/store/new-system-registration");
  await systems.idle();
  assert.equal(errors.length, 1);
  assert.match(errors[0], /^switching the VM to \/nix\/store\/new-system failed: .*switch-to-configuration test exited with 4 in the guest: warning: the following units failed/);
  assert.equal(guest.current, "/nix/store/new-system");

  guest.ran.length = 0;
  logged.length = 0;
  systems.built("/nix/store/new-system", "/nix/store/new-system-registration");
  await systems.idle();
  t.mock.restoreAll();
  assert.deepEqual(errors.slice(1), []);
  assert.equal(changes(guest).filter((command) => command.includes("'/nix/store/new-system/bin/switch-to-configuration' test")).length, 1, guest.ran.join("\n"));
  assert.equal(reached(guest, "/nix/store/new-system"), true, JSON.stringify(guest, null, 1));
  assert.deepEqual(
    logged.filter((line) => line.includes("already runs")),
    [],
  );
});

test("a failed switch is reported and the next system is still switched to; one that broke the agent is fatal and ends switching", async () => {
  const errors = [];
  const fatal = [];
  const systems = new SystemSwitch(new AbortController().signal, (error) => errors.push(error.message), (error) => fatal.push(error.message));
  const guest = fakeGuest("/nix/store/old-system", ["switch"]);
  systems.attach(guest);
  systems.built("/nix/store/bad-system", "/nix/store/bad-system-registration");
  await systems.idle();
  assert.equal(errors.length, 1);
  assert.match(errors[0], /^switching the VM to \/nix\/store\/bad-system failed: .*switch-to-configuration test exited with 4 in the guest: activation script failed/);
  systems.built("/nix/store/good-system", "/nix/store/good-system-registration");
  await systems.idle();
  assert.equal(reached(guest, "/nix/store/good-system"), true);

  guest.broken = new Error("guest agent did not answer");
  guest.exec = async () => Promise.reject(guest.broken);
  systems.built("/nix/store/next-system", "/nix/store/next-system-registration");
  await systems.idle();
  assert.equal(fatal.length, 1);
  systems.built("/nix/store/later-system", "/nix/store/later-system-registration");
  await systems.idle();
  assert.equal(fatal.length, 1, "no switch after a fatal one");
});
