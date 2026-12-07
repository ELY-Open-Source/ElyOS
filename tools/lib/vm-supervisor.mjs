// Keeps a VM's lock and process group apart from the tool that starts it: the VM's processes are gone before the lock is released, also when that tool is killed.
import { spawn, spawnSync } from "node:child_process";
import { closeSync, mkdirSync, openSync, writeSync } from "node:fs";
import path from "node:path";
import readline from "node:readline";
import { fileURLToPath } from "node:url";
import { pollUntil } from "./poll.mjs";

const SUPERVISOR = fileURLToPath(import.meta.url);
/** Exit code of the supervisor when another holds the lock; flock(1) reports a conflict with it. */
export const LOCK_BUSY = 75;
/** How long the VM's processes get to exit after SIGTERM before they get SIGKILL: QEMU and virtiofsd exit within a second. */
export const GROUP_TERM_TIMEOUT_MS = 30000;
/** How long the VM's processes get to disappear after SIGKILL before the supervisor reports them; it keeps the lock until they are gone. */
export const GROUP_KILL_TIMEOUT_MS = 10000;

/** Whether process group pgid has a process left; kill is process.kill or a stand-in. */
export function groupAlive(pgid, kill = process.kill) {
  try {
    kill(-pgid, 0);
    return true;
  } catch (error) {
    if (error.code === "ESRCH") return false;
    throw error;
  }
}

/**
 * Sends SIGTERM to process group pgid and waits until it has no process, sending SIGKILL after termTimeoutMs. When
 * processes are left killTimeoutMs after that, calls onStuck with the timeout and waits on without limit. A signal
 * that cannot be sent goes to onError and the waiting goes on. Returns the signal that ended the group, or null when it was empty.
 */
export async function stopGroup(pgid, { termTimeoutMs, killTimeoutMs, intervalMs = 20, kill = process.kill, now, delay, log = () => {}, onError, onStuck }) {
  const gone = () => !groupAlive(pgid, kill);
  const poll = (timeoutMs, what) => pollUntil(gone, { timeoutMs, intervalMs, what, now, delay });
  for (const [signal, timeoutMs] of [
    ["SIGTERM", termTimeoutMs],
    ["SIGKILL", killTimeoutMs],
  ]) {
    try {
      if (gone()) return signal === "SIGTERM" ? null : "SIGTERM";
      kill(-pgid, signal);
    } catch (error) {
      if (error.code !== "ESRCH") onError(new Error(`sending ${signal} to process group ${pgid}: ${error.message}`));
    }
    try {
      await poll(timeoutMs, `process group ${pgid} to exit after ${signal}`);
      return signal;
    } catch (error) {
      if (signal === "SIGTERM") log(error.message);
      else onStuck(error);
    }
  }
  await poll(Number.POSITIVE_INFINITY, `process group ${pgid} to exit`);
  return "SIGKILL";
}

/** Parses one status line the supervisor writes to its fd 3. */
export function parseStatus(line) {
  const message = JSON.parse(line);
  if (!["locked", "started", "stuck", "exited"].includes(message.event)) throw new Error(`unknown supervisor status ${line}`);
  return message;
}

/**
 * Copies source to destination, pausing source while destination is full, without ending destination. Resolves once
 * source has closed and destination has taken every chunk copied to it; fails on the first write error, naming `name`.
 */
function forward(source, destination, name) {
  return new Promise((resolve, reject) => {
    let writing = 0;
    let closed = false;
    let failed = null;
    const settle = () => {
      if (failed) return reject(new Error(`forwarding the VM supervisor's ${name}: ${failed.message}`));
      if (!(closed && writing === 0)) return;
      // Only here: a failed destination emits "error" after the write's callback, and it stays failed.
      destination.off("error", onError);
      resolve();
    };
    const onError = (error) => {
      failed ??= error;
      settle();
    };
    destination.on("error", onError);
    source.on("data", (chunk) => {
      writing += 1;
      const more = destination.write(chunk, (error) => {
        writing -= 1;
        if (error) failed ??= error;
        settle();
      });
      if (!more) {
        source.pause();
        destination.once("drain", () => source.resume());
      }
    });
    source.once("close", () => {
      closed = true;
      settle();
    });
  });
}

/**
 * Starts a supervisor that takes an exclusive flock on `lock` (`busy` is the error when another holds it) and then
 * runs one command on start(). It lives in its own session, so killing this process does not kill it; stop(), or this
 * process ending in any way, closes its stdin, on which it ends the command's process group. Its stdout and stderr,
 * and the VM's unless they go to a file, are pipes that this process copies to output.stdout and output.stderr: neither
 * holds this process's own, so whoever reads those sees them end when this process exits. entry is the supervisor's
 * script, which tests replace.
 */
export function supervise({
  lock,
  busy,
  output = { stdout: process.stdout, stderr: process.stderr },
  termTimeoutMs = GROUP_TERM_TIMEOUT_MS,
  killTimeoutMs = GROUP_KILL_TIMEOUT_MS,
  entry = SUPERVISOR,
}) {
  const child = spawn(process.execPath, [entry, JSON.stringify({ lock, termTimeoutMs, killTimeoutMs })], {
    detached: true,
    stdio: ["pipe", "pipe", "pipe", "pipe"],
  });
  const forwarded = [forward(child.stdout, output.stdout, "stdout"), forward(child.stderr, output.stderr, "stderr")];
  // Promises here only resolve, so none is left rejected when its caller has stopped waiting.
  const messages = {};
  const message = (event) => {
    messages[event] ??= Promise.withResolvers();
    return messages[event].promise;
  };
  const statusDone = new Promise((resolve) => {
    const lines = readline.createInterface({ input: child.stdio[3] });
    lines.on("line", (line) => {
      const status = parseStatus(line);
      message(status.event);
      messages[status.event].resolve(status);
    });
    lines.on("close", resolve);
  });
  const outputWritten = Promise.all(forwarded).then(
    () => null,
    (error) => error,
  );
  // Settles when the supervisor exits, or when it reports processes it cannot end: then it keeps the lock until they are gone, and this process need not wait for it.
  // Either way only once output has taken what was forwarded to it.
  const outcome = new Promise((resolve) => {
    child.once("error", (error) => resolve({ error }));
    child.once("exit", async (code, signal) => {
      await statusDone;
      const error = await outputWritten;
      resolve(error ? { error } : { code, how: code ?? `signal ${signal}` });
    });
    message("stuck").then(async (stuck) => {
      child.unref();
      for (const stream of [child.stdout, child.stderr, child.stdio[3]]) stream.destroy();
      resolve({ stuck, error: await outputWritten });
    });
  });
  const failure = (end, what) => end.error ?? new Error(`the VM supervisor exited with ${end.how} ${what}; its output is above or in the VM output`);
  child.stdin.on("error", (error) => {
    if (error.code !== "EPIPE") throw error;
  });
  return {
    /** Resolves once the supervisor holds the lock. */
    async locked() {
      const end = await Promise.race([message("locked").then(() => null), outcome]);
      if (end === null) return;
      throw end.code === LOCK_BUSY ? new Error(busy) : failure(end, `before taking ${lock}`);
    },
    /**
     * Runs argv in cwd with env added, in a new process group; output is a file for its stdout and stderr, or null for
     * this process's. Resolves with its pid, which is also its process group id.
     */
    async start({ argv, cwd, env, output: file = null }) {
      child.stdin.write(`${JSON.stringify({ argv, cwd, env, output: file })}\n`);
      const end = await Promise.race([message("started"), outcome.then((value) => ({ end: value }))]);
      if (end.end) throw failure(end.end, `before starting ${argv[0]}`);
      return end.pid;
    },
    /**
     * Resolves with the command's exit code or "signal NAME" once none of its processes is left. Fails when the
     * supervisor failed, also after the processes are gone, and at once when processes are left after SIGKILL.
     */
    async exited() {
      const end = await outcome;
      if (end.stuck) throw new Error(`${end.stuck.error}; the VM supervisor (pid ${child.pid}) holds ${lock} until they are gone${end.error ? `; ${end.error.message}` : ""}`);
      const report = messages.exited && (await messages.exited.promise);
      if (report?.errors.length) throw new Error(`the VM exited with ${report.code}, but its supervisor failed: ${report.errors.join("; ")}`);
      if (end.code === 0 && report) return report.code;
      throw failure(end, "before reporting the exit of its command");
    },
    /** Resolves once the supervisor has exited, or reported processes it cannot end, and output has taken what was copied to it. */
    async finished() {
      await outcome;
    },
    stop() {
      if (!child.stdin.writableEnded) child.stdin.end();
    },
  };
}

/**
 * The supervisor process: see supervise(); kill, closeLog and closeNull stand in for process.kill, closing the VM's log file and closing the /dev/null over its fd 3 in tests. Once the VM runs, nothing may keep
 * it from ending the VM's process group: failures to write the log or the status are collected and reported after that.
 */
export async function runSupervisor({ lock, termTimeoutMs, killTimeoutMs }, { kill = process.kill, closeLog = closeSync, closeNull = closeSync } = {}) {
  const errors = [];
  let logFd = 2;
  const attempt = (what, action) => {
    try {
      return action();
    } catch (error) {
      errors.push(`${what}: ${error.message}`);
      return undefined;
    }
  };
  const log = (message) => attempt("writing the log", () => writeSync(logFd, `[vm-supervisor] ${message}\n`));
  const status = (message) => attempt("reporting to the tool", () => writeSync(3, `${JSON.stringify(message)}\n`));
  const finish = (code) => {
    if (errors.length) log(`failed: ${errors.join("; ")}`);
    if (logFd !== 2) attempt("closing the log", () => closeLog(logFd));
    status({ event: "exited", code, errors });
    process.exit(errors.length ? 1 : 0);
  };

  // Until the lock is held there is no VM to end, so failures here end the supervisor at once.
  mkdirSync(path.dirname(lock), { recursive: true });
  const fd = openSync(lock, "w");
  const flock = spawnSync("flock", ["--nonblock", "--conflict-exit-code", String(LOCK_BUSY), "3"], { stdio: ["ignore", "inherit", "inherit", fd] });
  if (flock.error) throw flock.error;
  if (flock.status === LOCK_BUSY) process.exit(LOCK_BUSY);
  if (flock.status !== 0) throw new Error(`flock ${lock} exited with ${flock.status ?? flock.signal}`);
  status({ event: "locked" });

  let requestStop;
  const stopRequested = new Promise((resolve) => {
    requestStop = resolve;
  });
  for (const signal of ["SIGINT", "SIGTERM", "SIGHUP"]) process.on(signal, () => requestStop(signal));
  process.stdin.on("error", (error) => {
    errors.push(`reading stdin: ${error.message}`);
    requestStop("an error on stdin");
  });
  const lines = readline.createInterface({ input: process.stdin });
  const request = new Promise((resolve) => {
    lines.once("line", (line) => resolve(attempt("reading the start request", () => JSON.parse(line)) ?? null));
    lines.once("close", () => resolve(null));
  });
  lines.on("close", () => requestStop("the end of stdin"));
  const start = await Promise.race([request, stopRequested.then(() => null)]);
  if (start === null) return finish(null);

  let devNull;
  const vm = attempt(`starting ${start.argv[0]}`, () => {
    if (start.output !== null) logFd = openSync(start.output, "w");
    const out = logFd === 2 ? "inherit" : logFd;
    // /dev/null over fd 3, which the VM would otherwise inherit: the status pipe must close when this process exits.
    devNull = openSync("/dev/null", "r");
    return spawn(start.argv[0], start.argv.slice(1), { cwd: start.cwd, detached: true, env: { ...process.env, ...start.env }, stdio: ["ignore", out, out, devNull] });
  });
  // Apart from the start: once the VM runs, a failure here must not lose its process group.
  if (devNull !== undefined) attempt(`closing /dev/null after starting ${start.argv[0]}`, () => closeNull(devNull));
  if (vm === undefined) return finish(null);
  if (vm.pid === undefined) {
    const error = await new Promise((resolve) => vm.once("error", resolve));
    log([`cannot start ${start.argv[0]}: ${error.message}`, ...errors].join("; "));
    process.exit(1);
  }

  // From here on every step either cannot fail or is attempted, so the group is always ended.
  status({ event: "started", pid: vm.pid });
  const vmExited = new Promise((resolve) => vm.once("exit", (code, signal) => resolve(code ?? `signal ${signal}`)));
  const reason = await Promise.race([vmExited.then((code) => `the VM exited with ${code}`), stopRequested]);
  log(`stopping process group ${vm.pid}: ${reason}`);
  const ended = await stopGroup(vm.pid, {
    termTimeoutMs,
    killTimeoutMs,
    kill,
    log,
    onError: (error) => errors.push(error.message),
    onStuck: (error) => {
      errors.push(error.message);
      log(`${error.message}; holding ${lock} until they are gone`);
      status({ event: "stuck", error: error.message });
    },
  });
  const code = await vmExited;
  log(`process group ${vm.pid} is gone${ended ? ` after ${ended}` : ""}; releasing ${lock}`);
  finish(code);
}

if (process.argv[1] === SUPERVISOR) await runSupervisor(JSON.parse(process.argv[2]));
