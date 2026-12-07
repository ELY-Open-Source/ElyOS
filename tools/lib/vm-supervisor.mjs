// Keeps a VM's lock and process group apart from the tool that starts it: the VM's processes are gone before the lock is released, also when that tool is killed.
import { spawn, spawnSync } from "node:child_process";
import { closeSync, ftruncateSync, mkdirSync, openSync, writeSync } from "node:fs";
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
/**
 * The longest status line, newline included. Of a run's lines at most seven are unread at a time: locked, started, exited,
 * a stuck for the VM and one for a rebuild, one rebuilt, as the tool asks for the next rebuild only once it has read
 * the last one's, and released. So together they stay far below the smallest send buffer Linux gives a socket, and writing them never waits on the tool.
 */
export const STATUS_LINE_MAX_BYTES = 256;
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

/** How many errors a status line that would be too long keeps; it counts the rest. */
const STATUS_ERRORS_KEPT = 3;

/**
 * The status line for message, within STATUS_LINE_MAX_BYTES. Only error texts make one longer: then each is cut, ending
 * in "…", and of a list the first STATUS_ERRORS_KEPT are kept and the rest counted. The log has them in full.
 */
export function statusLine(message) {
  for (const length of [Number.POSITIVE_INFINITY, 160, 80, 40, 0]) {
    const cut = (text) => (text.length > length ? `${text.slice(0, length)}…` : text);
    const short = { ...message };
    if (short.error !== undefined) short.error = cut(short.error);
    if (short.errors !== undefined) {
      const kept = length === Number.POSITIVE_INFINITY ? short.errors : short.errors.slice(0, STATUS_ERRORS_KEPT);
      short.errors = [...kept.map(cut), ...(kept.length < short.errors.length ? [`${short.errors.length - kept.length} more`] : [])];
    }
    const line = `${JSON.stringify(short)}\n`;
    if (Buffer.byteLength(line) <= STATUS_LINE_MAX_BYTES) return line;
  }
  throw new Error(`the ${message.event} status does not fit in ${STATUS_LINE_MAX_BYTES} bytes`);
}

/**
 * The failures in messages, what supervise() reports from finished(): its status lines in any order, then how it ended.
 * Empty when none is: then the supervisor ended every process group it ran and released its lock. A rebuild it could
 * not start or give its output files to is its failure; nix's own failure, a cancelled rebuild and one refused while it
 * stops are not, nor is the VM's exit code, nor ending with LOCK_BUSY before holding the lock, which locked() reports.
 * A non-zero exit is a reason of its own unless released, its last status, gave the errors it exits for.
 * Each reason is the text exited() and rebuild() fail with.
 */
export function conclusion(messages) {
  const reasons = [];
  for (const message of messages) {
    if (message.event === "stuck") reasons.push(`${message.error}; the VM supervisor holds its lock until they are gone`);
    else if (message.event === "exited" && message.errors.length) reasons.push(`the VM exited with ${message.code}, but its supervisor failed: ${message.errors.join("; ")}`);
    else if (message.event === "released" && message.errors.length) reasons.push(`after the VM exited, its supervisor failed: ${message.errors.join("; ")}`);
    else if (message.event === "spawn-error") reasons.push(message.error);
    else if (message.event === "rebuilt" && message.error !== undefined) reasons.push(`the VM supervisor could not run a rebuild: ${message.error}`);
  }
  const locked = messages.some((message) => message.event === "locked");
  const explained = messages.some((message) => message.event === "released") && reasons.length > 0;
  for (const message of messages) {
    if (message.event === "ended" && message.how !== 0 && (locked || message.how !== LOCK_BUSY) && !explained) reasons.push(`the VM supervisor exited with ${message.how}`);
  }
  return reasons;
}

/** Parses one status line the supervisor writes to its fd 3. */
export function parseStatus(line) {
  const message = JSON.parse(line);
  if (!["locked", "started", "stuck", "exited", "rebuilt", "released"].includes(message.event)) throw new Error(`unknown supervisor status ${line}`);
  return message;
}

/**
 * Starts a supervisor that takes an exclusive flock on `lock` (`busy` is the error when another holds it) and then
 * runs one command on start(). It lives in its own session, so killing this process does not kill it; stop(), or this
 * process ending in any way, closes its stdin, on which it ends the command's process group. Once the command has started,
 * the lock is released only when its group is gone and stdin has ended: one that exits by itself leaves it held until stop().
 * Rebuilds it runs on rebuild() are under the lock as well: each in a process group of its own, which it ends with the VM's. Its stdout and stderr, and
 * the command's, go to the file `log`, which it empties once it holds the lock: no output of this process's can hold it
 * up. entry is the supervisor's script, which tests replace; close stands in for closing this process's copy of the log in tests.
 */
export function supervise({ lock, busy, log, termTimeoutMs = GROUP_TERM_TIMEOUT_MS, killTimeoutMs = GROUP_KILL_TIMEOUT_MS, entry = SUPERVISOR }, { close = closeSync } = {}) {
  mkdirSync(path.dirname(log), { recursive: true });
  const logFd = openSync(log, "a");
  let child;
  try {
    child = spawn(process.execPath, [entry, JSON.stringify({ lock, termTimeoutMs, killTimeoutMs })], {
      detached: true,
      stdio: ["pipe", logFd, logFd, "pipe"],
    });
  } catch (error) {
    closeSync(logFd);
    throw error;
  }
  // From here on the supervisor may run, so nothing may throw before the caller has the handle to stop it: failures go to locked().
  // Without stdio, as after EMFILE, the spawn failed and "error" follows.
  const status = child.stdio?.[3];
  const stop = () => {
    if (child.stdin && !child.stdin.writableEnded) child.stdin.end();
  };
  let setupError = null;
  try {
    close(logFd);
  } catch (error) {
    setupError = new Error(`closing ${log} once the VM supervisor runs: ${error.message}`);
    stop();
  }
  // Promises here only resolve, so none is left rejected when its caller has stopped waiting.
  const messages = {};
  const message = (event) => {
    messages[event] ??= Promise.withResolvers();
    return messages[event].promise;
  };
  // Who waits for a rebuild's end, in the order the rebuilds were asked for.
  const rebuilt = [];
  // Every status line read, then how the supervisor ended, for conclusion().
  const received = [];
  const statusDone = new Promise((resolve) => {
    if (!status) return resolve();
    const lines = readline.createInterface({ input: status });
    lines.on("line", (line) => {
      const report = parseStatus(line);
      received.push(report);
      if (report.event === "rebuilt") return rebuilt.shift()?.resolve(report);
      message(report.event);
      messages[report.event].resolve(report);
    });
    lines.on("close", resolve);
  });
  // Settles when the supervisor exits, or when it reports processes it cannot end: then it keeps the lock until they are gone, and this process need not wait for it.
  const outcome = new Promise((resolve) => {
    child.once("error", (error) => {
      received.push({ event: "spawn-error", error: error.message });
      resolve({ error });
    });
    child.once("exit", async (code, signal) => {
      await statusDone;
      const how = code ?? `signal ${signal}`;
      received.push({ event: "ended", how });
      resolve({ code, how });
    });
    message("stuck").then((stuck) => {
      child.unref();
      status.destroy();
      resolve({ stuck });
    });
  });
  const failure = (end, what) => end.error ?? new Error(`the VM supervisor exited with ${end.how} ${what}`);
  const stuck = (end) => new Error(conclusion([{ event: "stuck", error: end.stuck.error }])[0]);
  child.stdin?.on("error", (error) => {
    if (error.code !== "EPIPE") throw error;
  });
  return {
    /** Resolves once the supervisor holds the lock. */
    async locked() {
      if (setupError) throw setupError;
      const end = await Promise.race([message("locked").then(() => null), outcome]);
      if (end === null) return;
      throw end.code === LOCK_BUSY ? new Error(busy) : failure(end, `before taking ${lock}`);
    },
    /** Runs argv in cwd with env added, in a new process group. Resolves with its pid, which is also its process group id. */
    async start({ argv, cwd, env }) {
      // Not after stop(): the supervisor then exits, and that ends the wait below.
      if (child.stdin && !child.stdin.writableEnded) child.stdin.write(`${JSON.stringify({ argv, cwd, env })}\n`);
      const end = await Promise.race([message("started"), outcome.then((value) => ({ end: value }))]);
      if (end.end) throw failure(end.end, `before starting ${argv[0]}`);
      return end.pid;
    },
    /**
     * Resolves with the command's exit code or "signal NAME" once none of its processes is left; the supervisor then
     * holds the lock until stop(). Fails when the supervisor failed, also after the processes are gone, and at once when
     * processes are left after SIGKILL.
     */
    async exited() {
      const end = await Promise.race([message("exited").then((report) => ({ report })), outcome]);
      if (end.stuck) throw stuck(end);
      const { report } = end;
      if (report?.errors.length) throw new Error(conclusion([report])[0]);
      if (report) return report.code;
      throw failure(end, "before reporting the exit of its command");
    },
    /**
     * Has the supervisor run argv after the VM has started, one at a time, in a process group of its own with stdout and
     * stderr written to the files of those names; what argv leaves in its group is ended after it exits. Resolves with
     * {code}, its exit code or "signal NAME", once none of its processes is left, or with {error} when it could not run or
     * the supervisor ended or failed first. Never rejects.
     */
    async rebuild({ argv, stdout, stderr }) {
      if (!child.stdin || child.stdin.writableEnded) return { error: "the VM supervisor is stopped" };
      const waiter = Promise.withResolvers();
      rebuilt.push(waiter);
      child.stdin.write(`${JSON.stringify({ rebuild: { argv, stdout, stderr } })}\n`);
      const end = await Promise.race([waiter.promise, outcome.then((value) => ({ end: value }))]);
      if (!end.end) return end.error === undefined && end.refused === undefined ? { code: end.code } : { error: end.error ?? end.refused };
      return { error: (end.end.stuck ? stuck(end.end) : failure(end.end, `before ${argv[0]} ended`)).message };
    },
    /** Has the supervisor end the running rebuild's process group, as it does the VM's; rebuild() then resolves. */
    cancelRebuild() {
      if (child.stdin && !child.stdin.writableEnded) child.stdin.write(`${JSON.stringify({ cancel: true })}\n`);
    },
    /**
     * Resolves once the supervisor has exited, or reported processes it cannot end, with every status it reported and then
     * how it ended ({event: "ended", how} or {event: "spawn-error", error}), for conclusion(). Never rejects.
     */
    async finished() {
      await outcome;
      return [...received];
    },
    stop,
  };
}

/**
 * The supervisor process: see supervise(); kill, closeNull and writeLog stand in for process.kill, closing the /dev/null over the VM's fd 3 and writing a log line in tests.
 * Once the VM runs, nothing may keep it from ending the VM's process group: failures to write the log or the status are
 * collected and reported after that. Neither can wait on the tool: the log is a file, and the status lines unread at a time are few, as STATUS_LINE_MAX_BYTES says, on a socket the tool reads, or has closed.
 */
export async function runSupervisor({ lock, termTimeoutMs, killTimeoutMs }, { kill = process.kill, closeNull = closeSync, writeLog = (text) => writeSync(2, text) } = {}) {
  const errors = [];
  const attempt = (what, action) => {
    try {
      return action();
    } catch (error) {
      errors.push(`${what}: ${error.message}`);
      return undefined;
    }
  };
  const log = (message) => attempt("writing the log", () => writeLog(`[vm-supervisor] ${message}\n`));
  const status = (message) => attempt("reporting to the tool", () => writeSync(3, statusLine(message)));
  const finish = (code) => {
    if (errors.length) log(`failed: ${errors.join("; ")}`);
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
  // stdout and stderr are the log, opened for appending: emptied only by the run that holds the lock.
  attempt("emptying the log", () => ftruncateSync(1, 0));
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
  // The first line asks to start the VM; later ones to start or cancel a rebuild, held until the VM has started.
  const held = [];
  let later = (line) => held.push(line);
  const request = new Promise((resolve) => {
    lines.once("line", (line) => {
      lines.on("line", (next) => later(next));
      resolve(attempt("reading the start request", () => JSON.parse(line)) ?? null);
    });
    lines.once("close", () => resolve(null));
  });
  lines.on("close", () => requestStop("the end of stdin"));
  const start = await Promise.race([request, stopRequested.then(() => null)]);
  if (start === null) return finish(null);
  const endGroup = (pgid) =>
    stopGroup(pgid, {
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

  let devNull;
  const vm = attempt(`starting ${start.argv[0]}`, () => {
    // /dev/null over fd 3, which the VM would otherwise inherit: the status pipe must close when this process exits.
    devNull = openSync("/dev/null", "r");
    return spawn(start.argv[0], start.argv.slice(1), { cwd: start.cwd, detached: true, env: { ...process.env, ...start.env }, stdio: ["ignore", "inherit", "inherit", devNull] });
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
  const rebuilds = runRebuilds(endGroup, status, log, (message) => errors.push(message));
  later = (line) => rebuilds.request(attempt("reading a rebuild request", () => JSON.parse(line)));
  for (const line of held.splice(0)) later(line);
  const vmExited = new Promise((resolve) => vm.once("exit", (code, signal) => resolve(code ?? `signal ${signal}`)));
  const reason = await Promise.race([vmExited.then((code) => `the VM exited with ${code}`), stopRequested]);
  log(`stopping process group ${vm.pid}: ${reason}`);
  // A rebuild runs on after the VM has exited by itself, until the tool stops, or dies.
  const rebuildsEnded = stopRequested.then(() => rebuilds.stop());
  const ended = await endGroup(vm.pid);
  const code = await vmExited;
  const reported = errors.length;
  if (reported) log(`failed: ${errors.join("; ")}`);
  status({ event: "exited", code, errors });
  await rebuildsEnded;
  log(`process group ${vm.pid} is gone${ended ? ` after ${ended}` : ""}, and no rebuild runs; releasing ${lock}`);
  if (errors.length > reported) log(`failed after the VM exited: ${errors.slice(reported).join("; ")}`);
  // The last status: every error after exited, the log's last writes' too, so that none is left out of it.
  status({ event: "released", errors: errors.slice(reported) });
  process.exit(errors.length ? 1 : 0);
}

/**
 * Runs the rebuilds asked for by request({rebuild: {argv, stdout, stderr}}) one at a time, each in a process group of its
 * own that endGroup ends once its leader exits, and reports each end as a rebuilt status; request({cancel: true}) ends the
 * running one's group at once. stop() refuses further rebuilds, ends the running one so, and resolves once it is gone.
 * What goes wrong apart from a rebuild's own failure goes to fail, as the tool asked for what it may not.
 */
function runRebuilds(endGroup, status, log, fail) {
  let running = null;
  let stopping = false;
  const report = (code, error) => status(error === undefined ? { event: "rebuilt", code } : { event: "rebuilt", code: null, error });
  const refuse = (reason) => status({ event: "rebuilt", code: null, refused: reason });
  const cancel = () => {
    if (running === null) return Promise.resolve();
    running.ending ??= endGroup(running.pid);
    return running.done;
  };
  const start = ({ argv, stdout, stderr }) => {
    if (stopping) return refuse("the VM supervisor is stopping");
    if (running !== null) return fail(`refused a rebuild of ${argv[0]}: rebuild ${running.pid} still runs`);
    const fds = [];
    let child;
    try {
      // /dev/null over fd 3, the status socket, which the rebuild would otherwise inherit.
      for (const [file, flags] of [
        [stdout, "w"],
        [stderr, "w"],
        ["/dev/null", "r"],
      ])
        fds.push(openSync(file, flags));
      child = spawn(argv[0], argv.slice(1), { detached: true, stdio: ["ignore", ...fds] });
    } catch (error) {
      return report(null, `starting ${argv[0]}: ${error.message}`);
    } finally {
      for (const fd of fds) {
        try {
          closeSync(fd);
        } catch (error) {
          fail(`closing a file of the rebuild of ${argv[0]}: ${error.message}`);
        }
      }
    }
    if (child.pid === undefined) return child.once("error", (error) => report(null, `starting ${argv[0]}: ${error.message}`));
    const rebuild = { pid: child.pid, ending: null };
    running = rebuild;
    log(`rebuild process group ${child.pid}: ${argv.join(" ")}`);
    rebuild.done = new Promise((resolve) => child.once("exit", (code, signal) => resolve(code ?? `signal ${signal}`))).then(async (code) => {
      // What it left in its group is ended before its end counts.
      rebuild.ending ??= endGroup(rebuild.pid);
      await rebuild.ending;
      running = null;
      log(`rebuild process group ${rebuild.pid} is gone; it exited with ${code}`);
      report(code);
    });
  };
  return {
    request(message) {
      if (message?.rebuild) start(message.rebuild);
      else if (message?.cancel) cancel();
      else if (message !== undefined) fail(`unknown request ${JSON.stringify(message).slice(0, 200)}`);
    },
    stop() {
      stopping = true;
      return cancel();
    },
  };
}

if (process.argv[1] === SUPERVISOR) await runSupervisor(JSON.parse(process.argv[2]));
