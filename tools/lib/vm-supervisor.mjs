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
/** How long the VM's processes get to disappear after SIGKILL before the supervisor fails. */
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
 * Sends SIGTERM to process group pgid and waits until it has no process, sending SIGKILL after termTimeoutMs;
 * throws when processes are left killTimeoutMs after that. Returns the signal that ended the group, or null when it was empty.
 */
export async function stopGroup(pgid, { termTimeoutMs, killTimeoutMs, intervalMs = 20, kill = process.kill, now, delay, log = () => {} }) {
  const poll = (timeoutMs, what) => pollUntil(() => !groupAlive(pgid, kill), { timeoutMs, intervalMs, what, now, delay });
  for (const [signal, timeoutMs] of [["SIGTERM", termTimeoutMs], ["SIGKILL", killTimeoutMs]]) {
    if (!groupAlive(pgid, kill)) return signal === "SIGTERM" ? null : "SIGTERM";
    try {
      kill(-pgid, signal);
    } catch (error) {
      if (error.code !== "ESRCH") throw error;
    }
    try {
      await poll(timeoutMs, `process group ${pgid} to exit after ${signal}`);
      return signal;
    } catch (error) {
      if (signal === "SIGKILL") throw error;
      log(error.message);
    }
  }
}

/** Parses one status line the supervisor writes to its fd 3. */
export function parseStatus(line) {
  const message = JSON.parse(line);
  if (!["locked", "started", "exited"].includes(message.event)) throw new Error(`unknown supervisor status ${line}`);
  return message;
}

/**
 * Starts a supervisor that takes an exclusive flock on `lock` (`busy` is the error when another holds it) and then
 * runs one command on start(). It lives in its own session, so killing this process does not kill it; stop(), or this
 * process ending in any way, closes its stdin, on which it ends the command's process group.
 */
export function supervise({ lock, busy, output = "inherit", termTimeoutMs = GROUP_TERM_TIMEOUT_MS, killTimeoutMs = GROUP_KILL_TIMEOUT_MS }) {
  const child = spawn(process.execPath, [SUPERVISOR, JSON.stringify({ lock, termTimeoutMs, killTimeoutMs })], {
    detached: true,
    stdio: ["pipe", output, output, "pipe"],
  });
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
  const outcome = new Promise((resolve) => {
    child.once("error", (error) => resolve({ error }));
    child.once("exit", async (code, signal) => {
      await statusDone;
      resolve({ code, how: code ?? `signal ${signal}` });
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
      child.stdin.write(`${JSON.stringify({ argv, cwd, env, output: file })}
`);
      const end = await Promise.race([message("started"), outcome.then((value) => ({ end: value }))]);
      if (end.end) throw failure(end.end, `before starting ${argv[0]}`);
      return end.pid;
    },
    /** Resolves with the command's exit code or "signal NAME" once none of its processes is left. */
    async exited() {
      const end = await outcome;
      if (end.code === 0 && messages.exited) return (await messages.exited.promise).code;
      throw failure(end, "before reporting the exit of its command");
    },
    stop() {
      if (!child.stdin.writableEnded) child.stdin.end();
    },
  };
}

/** The supervisor process: see supervise(). */
async function runSupervisor({ lock, termTimeoutMs, killTimeoutMs }) {
  let logFd = 2;
  // The tool that started this may be gone: then nobody reads these, and they must not stop the cleanup.
  const quietly = (write) => {
    try {
      write();
    } catch (error) {
      if (error.code !== "EPIPE") throw error;
    }
  };
  const log = (message) => quietly(() => writeSync(logFd, `[vm-supervisor] ${message}\n`));
  const status = (message) => quietly(() => writeSync(3, `${JSON.stringify(message)}\n`));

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
  const lines = readline.createInterface({ input: process.stdin });
  const request = new Promise((resolve) => {
    lines.once("line", (line) => resolve(JSON.parse(line)));
    lines.once("close", () => resolve(null));
  });
  lines.on("close", () => requestStop("the end of stdin"));
  const start = await Promise.race([request, stopRequested.then(() => null)]);
  if (start === null) process.exit(0);

  if (start.output !== null) logFd = openSync(start.output, "w");
  const vm = spawn(start.argv[0], start.argv.slice(1), {
    cwd: start.cwd,
    detached: true,
    env: { ...process.env, ...start.env },
    // /dev/null over fd 3, which the VM would otherwise inherit: the status pipe must close when this process exits.
    stdio: ["ignore", logFd === 2 ? "inherit" : logFd, logFd === 2 ? "inherit" : logFd, openSync("/dev/null", "r")],
  });
  if (vm.pid === undefined) {
    const error = await new Promise((resolve) => vm.once("error", resolve));
    log(`cannot start ${start.argv[0]}: ${error.message}`);
    process.exit(1);
  }
  status({ event: "started", pid: vm.pid });
  const vmExited = new Promise((resolve) => vm.once("exit", (code, signal) => resolve(code ?? `signal ${signal}`)));
  const reason = await Promise.race([vmExited.then((code) => `the VM exited with ${code}`), stopRequested]);
  log(`stopping process group ${vm.pid}: ${reason}`);
  const ended = await stopGroup(vm.pid, { termTimeoutMs, killTimeoutMs, log });
  const code = await vmExited;
  log(`process group ${vm.pid} is gone${ended ? ` after ${ended}` : ""}; releasing ${lock}`);
  status({ event: "exited", code });
  if (logFd !== 2) closeSync(logFd);
  process.exit(0);
}

if (process.argv[1] === SUPERVISOR) await runSupervisor(JSON.parse(process.argv[2]));
