import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { existsSync, mkdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import path from "node:path";
import readline from "node:readline";
import { Writable } from "node:stream";
import { after, test } from "node:test";
import { fileURLToPath, pathToFileURL } from "node:url";
import { pollUntil } from "./poll.mjs";
import { groupAlive, parseStatus, stopGroup, supervise } from "./vm-supervisor.mjs";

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
/** supervise(), stopped after the tests also when an assertion fails first. */
function supervised(options) {
  const run = supervise(options);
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
const run = supervise({ lock: ${JSON.stringify(lock)}, busy: "busy", termTimeoutMs: 2000 });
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
  let text = "";
  const sink = new Writable({
    write(chunk, _encoding, done) {
      text += chunk;
      done();
    },
  });
  const run = supervised({ lock, busy: "busy", output: { stdout: sink, stderr: sink } });
  await run.locked();
  await assert.rejects(run.start({ argv: ["/nonexistent/run-vm"], cwd: dir, env: {} }), /exited with 1 before starting \/nonexistent\/run-vm/);
  await assert.rejects(run.exited(), /exited with 1/);
  assert.equal(text, "[vm-supervisor] cannot start /nonexistent/run-vm: spawn /nonexistent/run-vm ENOENT\n");
  const next = supervised({ lock, busy: "busy" });
  await next.locked();
  next.stop();
});

test("a log write that fails, as on a full disk, does not skip ending the VM's processes, and the failure is reported", linuxOnly, async () => {
  const { dir, lock } = setUp("full");
  const run = supervised({ lock, busy: "busy" });
  await run.locked();
  const pgid = await run.start({ argv: [process.execPath, "fake-run.mjs", "0", "0"], cwd: dir, env: {}, output: "/dev/full" });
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
  await assert.rejects(run.exited(), new RegExp(`timed out after 200 ms waiting for process group ${pgid} to exit after SIGKILL.*holds .*stuck\\.lock until they are gone`));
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
const run = supervise({ lock: ${JSON.stringify(lock)}, busy: "busy", termTimeoutMs: 200, killTimeoutMs: 200, entry: ${JSON.stringify(entry)} });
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
  assert.match(output, /holds .*eof\.lock until they are gone/);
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

test("a failure to close the log reaches the tool with its reason", linuxOnly, async () => {
  const { dir, lock } = setUp("close");
  const entry = supervisorEntry(dir, "close-fails", `{ closeLog: () => { throw Object.assign(new Error("injected EIO"), { code: "EIO" }); } }`);
  const run = supervised({ lock, busy: "busy", entry });
  await run.locked();
  await run.start({ argv: [process.execPath, "-e", ""], cwd: dir, env: {}, output: path.join(dir, "close.log") });
  await assert.rejects(run.exited(), /the VM exited with 0, but its supervisor failed: closing the log: injected EIO/);
});

/** A destination with a 4 KiB buffer that takes each write 50 ms later, as a slow reader of a small pipe; given counts the bytes written to it, chunks holds what it has taken. */
function slowSink() {
  const sink = new Writable({
    highWaterMark: 4096,
    write(chunk, _encoding, done) {
      setTimeout(() => {
        sink.chunks.push(chunk);
        done();
      }, 50);
    },
  });
  sink.chunks = [];
  sink.given = 0;
  const write = sink.write;
  sink.write = (chunk, ...rest) => {
    sink.given += chunk.length;
    return write.call(sink, chunk, ...rest);
  };
  return sink;
}

const PRINT = (bytes) => `process.stdout.write(Buffer.alloc(${bytes}, "x")); process.stderr.write("done\\n");`;

test("exited() resolves only once a slow output has taken everything the VM wrote", linuxOnly, async () => {
  const { dir, lock } = setUp("slow");
  const [stdout, stderr] = [slowSink(), slowSink()];
  const run = supervised({ lock, busy: "busy", output: { stdout, stderr } });
  await run.locked();
  await run.start({ argv: [process.execPath, "-e", PRINT(1 << 20)], cwd: dir, env: {} });
  assert.equal(await run.exited(), 0);
  const out = Buffer.concat(stdout.chunks);
  assert.equal(out.length, 1 << 20);
  assert.equal(out.every((byte) => byte === 0x78), true);
  assert.match(Buffer.concat(stderr.chunks).toString(), /^done\n\[vm-supervisor\] stopping process group \d+: the VM exited with 0\n\[vm-supervisor\] process group \d+ is gone; releasing .*slow\.lock\n$/);
});

test("a write error on the output fails exited() with its reason", linuxOnly, async () => {
  const { dir, lock } = setUp("broken");
  const broken = new Writable({
    write(_chunk, _encoding, done) {
      done(Object.assign(new Error("injected EPIPE"), { code: "EPIPE" }));
    },
  });
  const run = supervised({ lock, busy: "busy", output: { stdout: broken, stderr: slowSink() } });
  await run.locked();
  await run.start({ argv: [process.execPath, "-e", PRINT(1)], cwd: dir, env: {} });
  await assert.rejects(run.exited(), /forwarding the VM supervisor's stdout: injected EPIPE/);
});

test("the tool's output through a slowly read pipe carries everything the VM wrote, and the tool exits with the VM's code", linuxOnly, async () => {
  const { dir, lock } = setUp("piped");
  writeFileSync(
    path.join(dir, "controller.mjs"),
    `import { supervise } from ${JSON.stringify(pathToFileURL(path.join(repo, "tools", "lib", "vm-supervisor.mjs")).href)};
const run = supervise({ lock: ${JSON.stringify(lock)}, busy: "busy" });
await run.locked();
await run.start({ argv: [process.execPath, "-e", ${JSON.stringify(PRINT(1 << 20))}], cwd: ${JSON.stringify(dir)}, env: {} });
process.exit(await run.exited());
`,
  );
  const controller = spawn(process.execPath, [path.join(dir, "controller.mjs")], { stdio: ["ignore", "pipe", "pipe"] });
  const chunks = [];
  // A slow reader: one chunk each 20 ms, so the pipe stays full while the VM writes.
  controller.stdout.on("data", (chunk) => {
    chunks.push(chunk);
    controller.stdout.pause();
    setTimeout(() => controller.stdout.resume(), 20);
  });
  let stderr = "";
  controller.stderr.on("data", (chunk) => (stderr += chunk));
  const [code] = await Promise.all([
    new Promise((resolve) => controller.once("exit", (status, signal) => resolve(status ?? signal))),
    new Promise((resolve) => controller.stdout.once("end", resolve)),
  ]);
  assert.equal(code, 0, stderr);
  const out = Buffer.concat(chunks);
  assert.equal(out.length, 1 << 20);
  assert.equal(out.every((byte) => byte === 0x78), true);
});

test("on processes left after SIGKILL, exited() fails at once, once output has taken everything given to it, and the lock stays held", linuxOnly, async () => {
  const { dir, lock } = setUp("stuck-out");
  const stuckFile = path.join(dir, "stuck");
  const entry = supervisorEntry(dir, "stuck-supervisor", `{ kill: (pid, signal) => (signal === 0 && existsSync(${JSON.stringify(stuckFile)}) ? true : process.kill(pid, signal)) }`);
  const [stdout, stderr] = [slowSink(), slowSink()];
  const run = supervised({ lock, busy: "busy", termTimeoutMs: 200, killTimeoutMs: 200, entry, output: { stdout, stderr } });
  await run.locked();
  // Writes on and on, so that output is still taking a write when the supervisor reports the stuck processes.
  await run.start({ argv: [process.execPath, "-e", `setInterval(() => process.stdout.write(Buffer.alloc(${64 << 10}, "x")), 10);`], cwd: dir, env: {} });
  await pollUntil(() => stdout.chunks.length > 0, { timeoutMs: 10000, intervalMs: 20, what: "the VM's output" });
  writeFileSync(stuckFile, "");
  run.stop();
  const started = performance.now();
  await assert.rejects(run.exited(), /holds .*stuck-out\.lock until they are gone/);
  assert.ok(performance.now() - started < 5000);
  assert.equal(Buffer.concat(stdout.chunks).length, stdout.given);
  assert.equal(Buffer.concat(stderr.chunks).length, stderr.given);
  // The supervisor's last line may arrive after its stuck status, on another pipe; the line before came 200 ms earlier.
  assert.match(Buffer.concat(stderr.chunks).toString(), /^\[vm-supervisor\] stopping process group \d+: the end of stdin\n\[vm-supervisor\] timed out after 200 ms waiting for process group \d+ to exit after SIGTERM/);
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

/** A destination whose every write fails, as a pipe whose reader is gone. */
function brokenSink() {
  return new Writable({
    write(_chunk, _encoding, done) {
      done(Object.assign(new Error("injected EPIPE"), { code: "EPIPE" }));
    },
  });
}

test("a write error on the output while the VM runs on stops it without stop(), fails exited() with the reason and how the supervisor ended, and frees the lock", { ...linuxOnly, timeout: 60000 }, async () => {
  const { dir, lock } = setUp("broken-running");
  const run = supervised({ lock, busy: "busy", output: { stdout: brokenSink(), stderr: slowSink() } });
  await run.locked();
  const pgid = await run.start({ argv: [process.execPath, "-e", `setInterval(() => process.stdout.write(Buffer.alloc(${64 << 10}, "x")), 10);`], cwd: dir, env: {} });
  await assert.rejects(run.exited(), /^Error: forwarding the VM supervisor's stdout: injected EPIPE; the VM exited with signal SIGTERM$/);
  assert.equal(groupAlive(pgid), false);
  await supervised({ lock, busy: "busy" }).locked();
});

test("when one output fails, exited() waits until the other, slow one has taken everything given to it", { ...linuxOnly, timeout: 60000 }, async () => {
  const { dir, lock } = setUp("broken-slow");
  const stderr = slowSink();
  const run = supervised({ lock, busy: "busy", output: { stdout: brokenSink(), stderr } });
  await run.locked();
  await run.start({ argv: [process.execPath, "-e", `process.stdout.write("x"); process.stderr.write(Buffer.alloc(${64 << 10}, "y"));`], cwd: dir, env: {} });
  await assert.rejects(run.exited(), /forwarding the VM supervisor's stdout: injected EPIPE/);
  assert.ok(stderr.given >= 64 << 10);
  assert.equal(Buffer.concat(stderr.chunks).length, stderr.given);
});

/** A destination that takes no write until release(), as a reader that has stopped; held counts the writes waiting. */
function gatedSink() {
  const held = [];
  let open = false;
  const sink = new Writable({
    write(_chunk, _encoding, done) {
      if (open) done();
      else held.push(done);
    },
  });
  sink.held = held;
  sink.release = () => {
    open = true;
    for (const done of held.splice(0)) done();
  };
  return sink;
}

/** Resolves once a new supervisor can take lock, which it then gives back. */
const lockFree = (lock) =>
  pollUntil(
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
    { timeoutMs: 20000, intervalMs: 100, what: `${lock} to be free` },
  );

test("while the tool's output takes nothing, stop() still ends the VM's processes and frees the lock; exited() then waits for the output", { ...linuxOnly, timeout: 60000 }, async () => {
  const { dir, lock } = setUp("output-stuck");
  const stderr = gatedSink();
  const run = supervised({ lock, busy: "busy", output: { stdout: slowSink(), stderr } });
  await run.locked();
  // Writes as fast as the pipe takes it, and waits while it is full, as QEMU does; exec keeps its pid the group's.
  const pgid = await run.start({ argv: ["sh", "-c", "exec yes vm-output >&2"], cwd: dir, env: {} });
  // Full once the VM sleeps, which yes does only while write(2) waits: the pipe from the supervisor then takes nothing either.
  await pollUntil(() => stderr.held.length > 0 && readFileSync(`/proc/${pgid}/stat`, "utf8").split(" ")[2] === "S", { timeoutMs: 10000, intervalMs: 20, what: "the pipe to be full" });
  let settled = false;
  const exited = run.exited().finally(() => {
    settled = true;
  });
  run.stop();
  await lockFree(lock);
  assert.equal(groupAlive(pgid), false);
  assert.equal(settled, false, "exited() waits until the output has taken what was forwarded to it");
  stderr.release();
  assert.equal(await exited, "signal SIGTERM");
});
