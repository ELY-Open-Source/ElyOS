import assert from "node:assert/strict";
import { spawn, spawnSync } from "node:child_process";
import { closeSync, existsSync, mkdirSync, readdirSync, readFileSync, readlinkSync, rmSync, writeFileSync } from "node:fs";
import path from "node:path";
import readline from "node:readline";
import { after, test } from "node:test";
import { fileURLToPath, pathToFileURL } from "node:url";
import { pollUntil } from "./poll.mjs";
import { conclusion, groupAlive, LOCK_BUSY, parseStatus, STATUS_LINE_MAX_BYTES, statusLine, stopGroup, supervise } from "./vm-supervisor.mjs";

/** A process group of `members` processes, of which `stubborn` ignore SIGTERM; kill acts on it like process.kill. */
function fakeGroup(members, stubborn) {
  const group = { members, stubborn, sent: [] };
  group.kill = (pid, signal) => {
    assert.equal(pid, -7);
    if (group.members === 0) throw Object.assign(new Error("kill ESRCH"), { code: "ESRCH" });
    if (signal !== 0) group.sent.push(signal);
    if (signal === "SIGTERM") group.members = group.stubborn;
    if (signal === "SIGKILL") group.members = 0;
  };
  return group;
}

function fakeClock() {
  let now = 0;
  return { now: () => now, delay: async (ms) => (now += ms) };
}

test("groupAlive is false only for ESRCH and passes other errors on", () => {
  assert.equal(groupAlive(7, fakeGroup(1, 0).kill), true);
  assert.equal(groupAlive(7, fakeGroup(0, 0).kill), false);
  const denied = () => {
    throw Object.assign(new Error("kill EPERM"), { code: "EPERM" });
  };
  assert.throws(() => groupAlive(7, denied), /EPERM/);
});

test("stopGroup sends SIGTERM, and SIGKILL only when processes outlive termTimeoutMs", async () => {
  const empty = fakeGroup(0, 0);
  assert.equal(await stopGroup(7, { termTimeoutMs: 100, killTimeoutMs: 100, kill: empty.kill, ...fakeClock() }), null);
  assert.deepEqual(empty.sent, []);

  const willing = fakeGroup(3, 0);
  assert.equal(await stopGroup(7, { termTimeoutMs: 100, killTimeoutMs: 100, kill: willing.kill, ...fakeClock() }), "SIGTERM");
  assert.deepEqual(willing.sent, ["SIGTERM"]);

  const stubborn = fakeGroup(3, 1);
  const logged = [];
  const clock = fakeClock();
  const ended = await stopGroup(7, { termTimeoutMs: 100, killTimeoutMs: 100, kill: stubborn.kill, log: (m) => logged.push(m), ...clock });
  assert.equal(ended, "SIGKILL");
  assert.deepEqual(stubborn.sent, ["SIGTERM", "SIGKILL"]);
  assert.ok(clock.now() >= 100);
  assert.match(logged[0], /timed out after 100 ms waiting for process group 7 to exit after SIGTERM/);
});

test("processes left after SIGKILL are reported through onStuck, and stopGroup waits on until they are gone", async () => {
  const sent = [];
  let probesAfterKill = 0;
  const kill = (_pid, signal) => {
    if (signal !== 0) sent.push(signal);
    else if (sent.includes("SIGKILL") && ++probesAfterKill > 10) throw Object.assign(new Error("kill ESRCH"), { code: "ESRCH" });
  };
  const stuck = [];
  const ended = await stopGroup(7, { termTimeoutMs: 50, killTimeoutMs: 50, intervalMs: 20, kill, onStuck: (error) => stuck.push(error.message), ...fakeClock() });
  assert.equal(ended, "SIGKILL");
  assert.deepEqual(sent, ["SIGTERM", "SIGKILL"]);
  assert.deepEqual(stuck, ["timed out after 50 ms waiting for process group 7 to exit after SIGKILL; last result: false"]);
  assert.equal(probesAfterKill, 11);
});

test("the conclusion of what a supervisor reported is a failure when any message reports one, in whatever order they came, and success only when none does", () => {
  let seed = 11;
  const random = () => {
    seed = (seed * 1103515245 + 12345) % 2 ** 31;
    return seed / 2 ** 31;
  };
  const pick = (items) => items[Math.floor(random() * items.length)];
  // Each with whether it reports a failure: nix's own failure, a cancelled rebuild, one refused while stopping and the VM's exit code are not the supervisor's.
  const kinds = [
    () => [{ event: "locked" }, false],
    () => [{ event: "started", pid: 4242 }, false],
    () => [{ event: "rebuilt", code: pick([0, 1, "signal SIGKILL"]) }, false],
    () => [{ event: "rebuilt", code: null, error: pick(["starting nix: spawn nix ENOENT", "starting nix: EISDIR: illegal operation on a directory, open '/w/.vm/preview/rebuild.stderr'"]) }, true],
    () => [{ event: "rebuilt", code: null, refused: "the VM supervisor is stopping" }, false],
    () => [{ event: "exited", code: pick([0, 7, null, "signal SIGTERM"]), errors: [] }, false],
    () => [{ event: "exited", code: pick([0, "signal SIGTERM"]), errors: ["writing the log: ENOSPC"] }, true],
    () => [{ event: "stuck", error: "timed out after 10000 ms waiting for process group 4243 to exit after SIGKILL" }, true],
    () => [{ event: "released", errors: [] }, false],
    () => [{ event: "released", errors: ["sending SIGTERM to process group 4243: EPERM"] }, true],
    () => [{ event: "ended", how: 0 }, false],
    () => [{ event: "ended", how: pick([1, "signal SIGKILL"]) }, true],
    () => [{ event: "spawn-error", error: "spawn EMFILE" }, true],
  ];
  for (let i = 0; i < 2000; i++) {
    const drawn = Array.from({ length: Math.floor(random() * 7) }, () => pick(kinds)());
    const failed = drawn.some(([, fails]) => fails);
    const messages = drawn.map(([message]) => message);
    for (let order = 0; order < 3; order++) {
      const reasons = conclusion(messages);
      assert.equal(reasons.length > 0, failed, JSON.stringify(messages));
      assert.ok(reasons.every((reason) => typeof reason === "string" && reason.length > 0), JSON.stringify(reasons));
      messages.sort(() => random() - 0.5);
    }
  }
  // A supervisor that found the lock taken ends with LOCK_BUSY, which locked() reports; one that held it may not.
  assert.deepEqual(conclusion([{ event: "ended", how: LOCK_BUSY }]), []);
  assert.equal(conclusion([{ event: "locked" }, { event: "ended", how: LOCK_BUSY }]).length, 1);
  // Without released, what failed after the VM exited is not known: the exit code is reported beside the other reasons.
  const unreleased = [{ event: "locked" }, { event: "started", pid: 4242 }, { event: "exited", code: 0, errors: ["writing the log: ENOSPC"] }, { event: "ended", how: 1 }];
  assert.deepEqual(conclusion(unreleased), ["the VM exited with 0, but its supervisor failed: writing the log: ENOSPC", "the VM supervisor exited with 1"]);
});

test("parseStatus rejects events it does not know", () => {
  assert.deepEqual(parseStatus('{"event":"started","pid":5}'), { event: "started", pid: 5 });
  assert.throws(() => parseStatus('{"event":"gone"}'), /unknown supervisor status/);
});

// The rest runs real processes: flock(1), process groups and sessions are Linux; a fake run script stands in for the VM.
const linuxOnly = process.platform === "linux" ? {} : { skip: "flock(1), process groups and sessions as the VM supervisor uses them are Linux" };
const repo = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..", "..");
const work = path.join(repo, ".cache", `vm-supervisor-test-${process.pid}`);
const runs = [];
after(() => {
  for (const run of runs) run.stop();
  rmSync(work, { recursive: true, force: true });
});
/** supervise() with its log beside the lock unless given, stopped after the tests also when an assertion fails first. */
function supervised(options, deps) {
  const run = supervise({ log: `${options.lock}.log`, ...options }, deps);
  runs.push(run);
  return run;
}

/** A fake VM run script: starts a helper in its process group (as the run script starts virtiofsd), then exits with 3 when told to or keeps running. */
const FAKE_RUN = `import { spawn } from "node:child_process";
const [ignoreTerm, exit] = process.argv.slice(2);
const helper = (ignoreTerm === "1" ? "process.on('SIGTERM', () => {});" : "") + "require('fs').writeFileSync('helper.ready', ''); setInterval(() => {}, 1000)";
spawn(process.execPath, ["-e", helper], { stdio: "ignore" });
if (exit === "1") process.exit(3);
setInterval(() => {}, 1000);
`;

/** A stand-in for the preview tool: starts the fake VM under a supervisor, prints its process group and waits to be killed. */
const CONTROLLER = (lock, dir) => `import { supervise } from ${JSON.stringify(pathToFileURL(path.join(repo, "tools", "lib", "vm-supervisor.mjs")).href)};
const run = supervise({ lock: ${JSON.stringify(lock)}, busy: "busy", log: ${JSON.stringify(`${lock}.log`)}, termTimeoutMs: 2000 });
await run.locked();
console.log(await run.start({ argv: [process.execPath, "fake-run.mjs", "1", "0"], cwd: ${JSON.stringify(dir)}, env: {} }));
setInterval(() => {}, 1000);
`;

/** A directory under the project's .cache/ with the fake run script, and a lock path beside it. */
function setUp(name) {
  const dir = path.join(work, name);
  mkdirSync(dir, { recursive: true });
  writeFileSync(path.join(dir, "fake-run.mjs"), FAKE_RUN);
  return { dir, lock: path.join(work, `${name}.lock`) };
}

const helperStarted = (dir) => pollUntil(() => existsSync(path.join(dir, "helper.ready")), { timeoutMs: 10000, intervalMs: 20, what: "the helper to start" });

const gone = (pgid) => pollUntil(() => !groupAlive(pgid), { timeoutMs: 20000, intervalMs: 20, what: `process group ${pgid} to be gone` });

test("killing the tool outright still ends the VM's processes, and the lock is held until they are gone", linuxOnly, async () => {
  const { dir, lock } = setUp("killed");
  writeFileSync(path.join(dir, "controller.mjs"), CONTROLLER(lock, dir));
  const controller = spawn(process.execPath, [path.join(dir, "controller.mjs")], { stdio: ["ignore", "pipe", "inherit"] });
  const first = await Promise.race([
    new Promise((resolve) => readline.createInterface({ input: controller.stdout }).once("line", resolve)),
    new Promise((resolve) => controller.once("exit", (code, signal) => resolve({ code, signal }))),
  ]);
  assert.equal(typeof first, "string", `the controller exited before printing the VM's process group: ${JSON.stringify(first)}`);
  const pgid = Number(first);
  assert.equal(groupAlive(pgid), true);
  await helperStarted(dir);

  controller.kill("SIGKILL");
  const during = supervised({ lock, busy: "busy" });
  await assert.rejects(during.locked(), { message: "busy" });
  assert.equal(groupAlive(pgid), true, "the helper ignores SIGTERM, so the group outlives the refused start");

  await gone(pgid);
  await lockFree(lock);
  const later = supervised({ lock, busy: "busy" });
  await later.locked();
  assert.equal(await later.start({ argv: [process.execPath, "-e", ""], cwd: dir, env: {} }) > 0, true);
  assert.equal(await later.exited(), 0);
});

test("when the VM exits, the processes it left behind are ended before exited() resolves", linuxOnly, async () => {
  const { dir, lock } = setUp("exits");
  const run = supervised({ lock, busy: "busy" });
  await run.locked();
  const pgid = await run.start({ argv: [process.execPath, "fake-run.mjs", "0", "1"], cwd: dir, env: {} });
  assert.equal(await run.exited(), 3);
  assert.equal(groupAlive(pgid), false);
});

test("after the VM exits by itself, the supervisor keeps the lock until stop(), so that what the tool still runs, as a rebuild, stays under it", linuxOnly, async () => {
  const { dir, lock } = setUp("held");
  const run = supervised({ lock, busy: "busy" });
  await run.locked();
  await run.start({ argv: [process.execPath, "-e", ""], cwd: dir, env: {} });
  assert.equal(await run.exited(), 0);
  await assert.rejects(supervised({ lock, busy: "busy" }).locked(), { message: "busy" });
  run.stop();
  await run.finished();
  await lockFree(lock);
});

test("stop() ends the VM's processes, with SIGKILL for those that ignore SIGTERM", linuxOnly, async () => {
  const { dir, lock } = setUp("stopped");
  const run = supervised({ lock, busy: "busy", termTimeoutMs: 300 });
  await run.locked();
  const pgid = await run.start({ argv: [process.execPath, "fake-run.mjs", "1", "0"], cwd: dir, env: {} });
  await helperStarted(dir);
  run.stop();
  assert.equal(await run.exited(), "signal SIGTERM");
  assert.equal(groupAlive(pgid), false);
});

test("a VM command that cannot start fails once, with the reason, and leaves the lock free", linuxOnly, async () => {
  const { dir, lock } = setUp("missing");
  const run = supervised({ lock, busy: "busy" });
  await run.locked();
  await assert.rejects(run.start({ argv: ["/nonexistent/run-vm"], cwd: dir, env: {} }), /exited with 1 before starting \/nonexistent\/run-vm/);
  await assert.rejects(run.exited(), /exited with 1/);
  assert.equal(readFileSync(`${lock}.log`, "utf8"), "[vm-supervisor] cannot start /nonexistent/run-vm: spawn /nonexistent/run-vm ENOENT\n");
  const next = supervised({ lock, busy: "busy" });
  await next.locked();
  next.stop();
});

test("a log write that fails, as on a full disk, does not skip ending the VM's processes, and the failure is reported", linuxOnly, async () => {
  const { dir, lock } = setUp("full");
  const run = supervised({ lock, busy: "busy", log: "/dev/full" });
  await run.locked();
  const pgid = await run.start({ argv: [process.execPath, "fake-run.mjs", "0", "0"], cwd: dir, env: {} });
  await helperStarted(dir);
  run.stop();
  await assert.rejects(run.exited(), /ENOSPC/);
  assert.equal(groupAlive(pgid), false);
  const next = supervised({ lock, busy: "busy" });
  await next.locked();
});

test("processes left after SIGKILL fail exited() at once, while the lock stays held until they are gone", linuxOnly, async () => {
  const { dir, lock } = setUp("stuck");
  const stuckFile = path.join(dir, "stuck");
  // A supervisor whose probe reports the group alive while stuckFile exists, as for processes SIGKILL cannot end.
  writeFileSync(
    path.join(dir, "stuck-supervisor.mjs"),
    `import { existsSync } from "node:fs";
import { runSupervisor } from ${JSON.stringify(pathToFileURL(path.join(repo, "tools", "lib", "vm-supervisor.mjs")).href)};
const kill = (pid, signal) => (signal === 0 && existsSync(${JSON.stringify(stuckFile)}) ? true : process.kill(pid, signal));
await runSupervisor(JSON.parse(process.argv[2]), { kill });
`,
  );
  const run = supervised({ lock, busy: "busy", termTimeoutMs: 200, killTimeoutMs: 200, entry: path.join(dir, "stuck-supervisor.mjs") });
  await run.locked();
  const pgid = await run.start({ argv: [process.execPath, "fake-run.mjs", "0", "0"], cwd: dir, env: {} });
  await helperStarted(dir);
  writeFileSync(stuckFile, "");
  run.stop();
  await assert.rejects(run.exited(), new RegExp(`timed out after 200 ms waiting for process group ${pgid} to exit after SIGKILL.*; the VM supervisor holds its lock until they are gone$`));
  await assert.rejects(supervised({ lock, busy: "busy" }).locked(), { message: "busy" });

  rmSync(stuckFile);
  await pollUntil(
    async () => {
      const next = supervised({ lock, busy: "busy" });
      await next.locked();
      return true;
    },
    { timeoutMs: 20000, intervalMs: 100, what: "the lock to be free once the group is gone" },
  );
});

/** Writes a supervisor entry that runs runSupervisor with `deps` (JavaScript source of its second argument) and returns its path. */
function supervisorEntry(dir, name, deps) {
  const entry = path.join(dir, `${name}.mjs`);
  const lib = pathToFileURL(path.join(repo, "tools", "lib", "vm-supervisor.mjs")).href;
  writeFileSync(entry, `import { existsSync } from "node:fs";\nimport { runSupervisor } from ${JSON.stringify(lib)};\nawait runSupervisor(JSON.parse(process.argv[2]), ${deps});\n`);
  return entry;
}

test("when processes outlive SIGKILL, the tool's output ends as soon as it exits, while the lock stays held", linuxOnly, async () => {
  const { dir, lock } = setUp("eof");
  const stuckFile = path.join(dir, "stuck");
  const entry = supervisorEntry(dir, "stuck-supervisor", `{ kill: (pid, signal) => (signal === 0 && existsSync(${JSON.stringify(stuckFile)}) ? true : process.kill(pid, signal)) }`);
  const lib = (name) => JSON.stringify(pathToFileURL(path.join(repo, "tools", "lib", name)).href);
  // Stands in for tools/preview.mjs: its stdout and stderr are what a pipeline or a caller like verify reads.
  writeFileSync(
    path.join(dir, "controller.mjs"),
    `import { existsSync, writeFileSync } from "node:fs";
import { pollUntil } from ${lib("poll.mjs")};
import { supervise } from ${lib("vm-supervisor.mjs")};
const run = supervise({ lock: ${JSON.stringify(lock)}, busy: "busy", log: ${JSON.stringify(`${lock}.log`)}, termTimeoutMs: 200, killTimeoutMs: 200, entry: ${JSON.stringify(entry)} });
await run.locked();
await run.start({ argv: [process.execPath, "fake-run.mjs", "0", "0"], cwd: ${JSON.stringify(dir)}, env: {} });
await pollUntil(() => existsSync(${JSON.stringify(path.join(dir, "helper.ready"))}), { timeoutMs: 10000, intervalMs: 20, what: "the helper" });
writeFileSync(${JSON.stringify(stuckFile)}, "");
run.stop();
await run.exited().catch((error) => console.log(error.message));
process.exit(1);
`,
  );
  const controller = spawn(process.execPath, [path.join(dir, "controller.mjs")], { stdio: ["ignore", "pipe", "pipe"] });
  let output = "";
  for (const stream of [controller.stdout, controller.stderr]) stream.on("data", (chunk) => (output += chunk));
  let ended = false;
  Promise.all([
    new Promise((resolve) => controller.stdout.once("end", resolve)),
    new Promise((resolve) => controller.stderr.once("end", resolve)),
    new Promise((resolve) => controller.once("exit", resolve)),
  ]).then(() => (ended = true));
  await pollUntil(() => ended, { timeoutMs: 10000, intervalMs: 20, what: `the controller's stdout and stderr to end; output so far: ${output}` });
  assert.equal(controller.exitCode, 1);
  assert.match(output, /holds its lock until they are gone/);
  assert.equal(existsSync(stuckFile), true);
  await assert.rejects(supervised({ lock, busy: "busy" }).locked(), { message: "busy" });

  rmSync(stuckFile);
  await pollUntil(
    async () => {
      await supervised({ lock, busy: "busy" }).locked();
      return true;
    },
    { timeoutMs: 20000, intervalMs: 100, what: "the lock to be free once the group is gone" },
  );
});

test("a failure to write the supervisor's last log line, where it releases the lock, reaches the tool with its reason", linuxOnly, async () => {
  const { dir, lock } = setUp("last-log");
  const entry = supervisorEntry(
    dir,
    "last-log-fails",
    `{ writeLog: (text) => { if (text.includes("releasing")) throw Object.assign(new Error("injected ENOSPC"), { code: "ENOSPC" }); process.stderr.write(text); } }`,
  );
  const run = supervised({ lock, busy: "busy", entry });
  await run.locked();
  await run.start({ argv: [process.execPath, "-e", ""], cwd: dir, env: {} });
  assert.equal(await run.exited(), 0);
  run.stop();
  const reasons = conclusion(await run.finished());
  assert.deepEqual(reasons, ["after the VM exited, its supervisor failed: writing the log: injected ENOSPC"]);
  await lockFree(lock);
});

test("a failure to close the placeholder over fd 3 still ends the VM's processes, reaches the tool with its reason and frees the lock", { ...linuxOnly, timeout: 60000 }, async () => {
  const { dir, lock } = setUp("devnull");
  const entry = supervisorEntry(dir, "close-fails", `{ closeNull: () => { throw Object.assign(new Error("injected EBADF"), { code: "EBADF" }); } }`);
  const run = supervised({ lock, busy: "busy", entry });
  await run.locked();
  const pgid = await run.start({ argv: [process.execPath, "fake-run.mjs", "0", "0"], cwd: dir, env: {} });
  await helperStarted(dir);
  run.stop();
  await assert.rejects(run.exited(), /the VM exited with signal SIGTERM, but its supervisor failed: closing \/dev\/null after starting .*: injected EBADF/);
  assert.equal(groupAlive(pgid), false);
  await supervised({ lock, busy: "busy" }).locked();
});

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

test("the VM's output and the supervisor's own go to the log, all of it, in the order written", linuxOnly, async () => {
  const { dir, lock } = setUp("logged");
  const run = supervised({ lock, busy: "busy" });
  await run.locked();
  await run.start({ argv: [process.execPath, "-e", `process.stdout.write(Buffer.alloc(${1 << 20}, "x")); process.stderr.write("done\\n");`], cwd: dir, env: {} });
  assert.equal(await run.exited(), 0);
  run.stop();
  await run.finished();
  const text = readFileSync(`${lock}.log`, "utf8");
  assert.equal(text.slice(0, 1 << 20), "x".repeat(1 << 20));
  assert.match(text.slice(1 << 20), /^done\n\[vm-supervisor\] stopping process group \d+: the VM exited with 0\n\[vm-supervisor\] process group \d+ is gone, and no rebuild runs; releasing .*logged\.lock\n$/);
});

test("the log is emptied by the run that takes the lock, and left alone by one that finds it taken", linuxOnly, async () => {
  const { dir, lock } = setUp("emptied");
  writeFileSync(`${lock}.log`, "from an earlier run\n");
  const run = supervised({ lock, busy: "busy" });
  await run.locked();
  await run.start({ argv: ["sh", "-c", "echo from this run; exec sleep 1000"], cwd: dir, env: {} });
  await pollUntil(() => readFileSync(`${lock}.log`, "utf8") === "from this run\n", { timeoutMs: 10000, intervalMs: 20, what: "the VM's line in the log" });
  await assert.rejects(supervised({ lock, busy: "busy" }).locked(), { message: "busy" });
  assert.equal(readFileSync(`${lock}.log`, "utf8"), "from this run\n");
  run.stop();
  assert.equal(await run.exited(), "signal SIGTERM");
});

/** The pid of the one process whose command line holds text, from /proc. */
function pidWith(text) {
  const pids = readdirSync("/proc").filter((name) => /^\d+$/.test(name) && Number(name) !== process.pid);
  const found = pids.filter((pid) => {
    try {
      return readFileSync(`/proc/${pid}/cmdline`, "utf8").includes(text);
    } catch (error) {
      if (error.code === "ENOENT" || error.code === "ESRCH") return false;
      throw error;
    }
  });
  assert.equal(found.length, 1, `processes with ${text} in their command line: ${found.join(", ")}`);
  return Number(found[0]);
}

test("while the tool is stopped and reads none of its status, a stop request to the supervisor still ends the VM's processes and frees the lock", { ...linuxOnly, timeout: 60000 }, async () => {
  const { dir, lock } = setUp("tool-stopped");
  writeFileSync(path.join(dir, "controller.mjs"), CONTROLLER(lock, dir));
  const controller = spawn(process.execPath, [path.join(dir, "controller.mjs")], { stdio: ["ignore", "pipe", "inherit"] });
  const exited = new Promise((resolve) => controller.once("exit", resolve));
  const pgid = Number(await new Promise((resolve) => readline.createInterface({ input: controller.stdout }).once("line", resolve)));
  await helperStarted(dir);
  controller.kill("SIGSTOP");
  try {
    process.kill(pidWith(JSON.stringify(lock)), "SIGTERM");
    await lockFree(lock);
    assert.equal(groupAlive(pgid), false);
  } finally {
    controller.kill("SIGKILL");
    await exited;
  }
});

/** Pids of the processes in process group pgid, from /proc. */
function groupMembers(pgid) {
  return readdirSync("/proc")
    .filter((name) => /^\d+$/.test(name))
    .filter((pid) => {
      try {
        const stat = readFileSync(`/proc/${pid}/stat`, "utf8");
        return Number(stat.slice(stat.lastIndexOf(")") + 2).split(" ")[2]) === pgid;
      } catch (error) {
        if (error.code === "ENOENT" || error.code === "ESRCH") return false;
        throw error;
      }
    })
    .map(Number);
}

/** What each open descriptor of process pid refers to, as /proc/<pid>/fd shows it. */
const openFiles = (pid) => readdirSync(`/proc/${pid}/fd`).map((fd) => readlinkSync(`/proc/${pid}/fd/${fd}`));

test("while the VM runs, neither its processes nor the supervisor hold the tool's stdout or stderr", { ...linuxOnly, timeout: 60000 }, async () => {
  const { dir, lock } = setUp("descriptors");
  writeFileSync(path.join(dir, "controller.mjs"), CONTROLLER(lock, dir));
  const controller = spawn(process.execPath, [path.join(dir, "controller.mjs")], { stdio: ["ignore", "pipe", "pipe"] });
  const exited = new Promise((resolve) => controller.once("exit", resolve));
  try {
    const pgid = Number(await new Promise((resolve) => readline.createInterface({ input: controller.stdout }).once("line", resolve)));
    await helperStarted(dir);
    // The tool's stdout and stderr as the tool holds them: a process that inherited either shows the same socket.
    const callers = [1, 2].map((fd) => readlinkSync(`/proc/${controller.pid}/fd/${fd}`));
    assert.equal(new Set(callers).size, 2, JSON.stringify(callers));
    const members = groupMembers(pgid);
    assert.equal(members.length, 2, "the fake run script and its helper");
    for (const pid of [pidWith(JSON.stringify(lock)), ...members]) {
      assert.deepEqual(openFiles(pid).filter((file) => callers.includes(file)), [], `process ${pid}`);
    }
  } finally {
    controller.kill("SIGKILL");
    await exited;
  }
});

test("a failure to close the log once the supervisor runs fails locked() with its reason, and the supervisor is stopped and frees the lock", { ...linuxOnly, timeout: 60000 }, async () => {
  const { lock } = setUp("close-log");
  const close = (fd) => {
    closeSync(fd);
    throw Object.assign(new Error("injected EIO"), { code: "EIO" });
  };
  const run = supervised({ lock, busy: "busy" }, { close });
  await assert.rejects(run.locked(), /closing .*close-log\.lock\.log once the VM supervisor runs: injected EIO/);
  await run.finished();
  await lockFree(lock);
});

test("every status line fits in STATUS_LINE_MAX_BYTES, however long or odd its error texts, and the seven lines unread at most stay far below a socket's smallest send buffer", () => {
  // Deterministic pseudo-random texts: empty to long, with control characters, which JSON writes as six bytes, and non-ASCII.
  let seed = 7;
  const random = () => {
    seed = (seed * 1103515245 + 12345) % 2 ** 31;
    return seed / 2 ** 31;
  };
  const text = () => Array.from({ length: Math.floor(random() * 3000) }, () => String.fromCharCode(Math.floor(random() * 0x800))).join("");
  for (let i = 0; i < 300; i++) {
    const errors = Array.from({ length: Math.floor(random() * 20) }, text);
    const stuckError = text();
    const messages = [
      { event: "locked" },
      { event: "started", pid: 4194304 },
      { event: "stuck", error: stuckError },
      { event: "exited", code: i % 2 ? "signal SIGKILL" : 255, errors },
      { event: "rebuilt", code: i % 2 ? "signal SIGKILL" : 1 },
      { event: "rebuilt", code: null, error: stuckError },
      { event: "released", errors },
    ];
    for (const message of messages) {
      const line = statusLine(message);
      assert.ok(line.endsWith("\n") && !line.slice(0, -1).includes("\n"), JSON.stringify(line));
      assert.ok(Buffer.byteLength(line) <= STATUS_LINE_MAX_BYTES, `${Buffer.byteLength(line)} bytes: ${line}`);
      const parsed = parseStatus(line);
      assert.equal(parsed.event, message.event);
      // A line that fits is the message itself; else each error text is the start of its own, cut with "…", and dropped errors are counted.
      const cutFrom = (got, text) => got === text || (got.endsWith("…") && text.startsWith(got.slice(0, -1)));
      if (Buffer.byteLength(JSON.stringify(message)) < STATUS_LINE_MAX_BYTES) assert.deepEqual(parsed, message);
      else if (message.error !== undefined) assert.ok(cutFrom(parsed.error, stuckError), parsed.error);
      else {
        const kept = parsed.errors.length > errors.length || /^\d+ more$/.test(parsed.errors.at(-1)) ? parsed.errors.slice(0, -1) : parsed.errors;
        assert.ok(kept.length > 0 && kept.every((got, j) => cutFrom(got, errors[j])), JSON.stringify(parsed.errors));
        if (kept.length < errors.length) assert.equal(parsed.errors.at(-1), `${errors.length - kept.length} more`);
      }
    }
  }
  // Linux never lets a socket's send buffer go below SOCK_MIN_SNDBUF, 4608 bytes on 64-bit: locked, started, exited, two stuck, one rebuilt and released take at most half of it.
  assert.ok(7 * STATUS_LINE_MAX_BYTES <= 4608 / 2);
});

test("a supervisor that cannot be spawned for want of file descriptors fails locked() and finished() with that reason, and leaves nothing unhandled", linuxOnly, () => {
  const { dir, lock } = setUp("emfile");
  const script = path.join(dir, "starved.mjs");
  writeFileSync(
    script,
    `import { closeSync, openSync } from "node:fs";
import { supervise } from ${JSON.stringify(pathToFileURL(path.join(repo, "tools", "lib", "vm-supervisor.mjs")).href)};
const held = [];
try {
  for (;;) held.push(openSync("/dev/null", "r"));
} catch (error) {
  if (error.code !== "EMFILE") throw error;
}
// One descriptor free: the log takes it, and none is left for the supervisor's pipes.
closeSync(held.pop());
const run = supervise({ lock: ${JSON.stringify(lock)}, busy: "busy", log: ${JSON.stringify(`${lock}.log`)} });
for (const fd of held) closeSync(fd);
const error = await run.locked().then(() => null, (failure) => failure);
await run.finished();
console.log(error?.code ?? "locked");
`,
  );
  const res = spawnSync("sh", ["-c", 'ulimit -n 64 && exec "$0" "$1"', process.execPath, script], { encoding: "utf8" });
  assert.equal(res.stderr, "");
  assert.equal(res.stdout, "EMFILE\n");
  assert.equal(res.status, 0);
});
