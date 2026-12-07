// The Linux side of tools/preview.mjs: starts the preview VM from its run script, keeps the guest's copy of shell/ in step, and the self-test.
import { cpSync, existsSync, mkdirSync, readdirSync, readFileSync, rmSync, statSync, utimesSync, watch, writeFileSync } from "node:fs";
import path from "node:path";
import { performance } from "node:perf_hooks";
import readline from "node:readline";
import { pollUntil } from "./poll.mjs";
import {
  changedPath,
  greeterReady,
  guestRoot,
  guestSyncCommand,
  guestUser,
  ipcTargets,
  layerNamespaces,
  oneLine,
  replaceOnce,
  syncDir,
  TARGETS,
  vmEnv,
  vmLayout,
} from "./preview.mjs";
import { GuestAgent } from "./qga.mjs";
import { supervise } from "./vm-supervisor.mjs";

const USER = "ely";
/** hosts/vm's initialPassword for USER, typed on the login screen. */
const PASSWORD = "ely";
/** How long one QML reload may take before the self-test fails: a first reload passed 60 s with five VMs on a host at load 15. */
const RELOAD_TIMEOUT_MS = 180000;
const SIGNALS = ["SIGINT", "SIGTERM", "SIGHUP"];

function log(message) {
  console.log(`[preview] ${message}`);
}

/** Writes why a run failed to stderr, or to stdout when stderr cannot take it: a broken stdout is often that reason. */
async function logFailure(message) {
  const line = `[preview] ${message}\n`;
  for (const stream of [process.stderr, process.stdout]) {
    if (!(await new Promise((resolve) => stream.write(line, resolve)))) return;
  }
}

function runScript(vm) {
  const bin = path.join(vm, "bin");
  const scripts = readdirSync(bin).filter((name) => /^run-.+-vm$/.test(name));
  if (scripts.length !== 1) throw new Error(`expected one run-*-vm script in ${bin}, found ${scripts.join(", ") || "none"}`);
  return path.join(bin, scripts[0]);
}

/** The file system steps before the VM starts; tests replace them to make a step fail. */
const STEPS = { rmSync, mkdirSync, runScript };

/**
 * Runs body(run) while a VM supervisor holds layout.lock. However body ends, by returning, by throwing or after an
 * interrupt, the supervisor is then stopped and waited for. Returns body's exit code, or 1 after writing the failure
 * and where the VM's output is, once: only after that, so that no output that is slow to take it can delay freeing the lock.
 */
async function withVm(layout, mode, body) {
  log(`output of the VM and its supervisor: ${layout.log}`);
  let run;
  let failure = null;
  try {
    run = supervise({ lock: layout.lock, busy: `another ${mode} of this worktree is running: ${layout.lock} is locked`, log: layout.log });
    await run.locked();
    log(`locked ${layout.lock}`);
    return await body(run);
  } catch (error) {
    failure = error;
    return 1;
  } finally {
    if (run) {
      run.stop();
      await run.finished();
    }
    if (failure) await logFailure(`${mode}: FAIL: ${failure.message}; see ${layout.log}`);
  }
}

/**
 * Starts the VM under its supervisor. run.stop(), or this process ending in any way, makes the supervisor end every
 * process of the VM; run.exited() resolves after that.
 */
async function startVm(run, vm, layout, shellDir, headless, steps) {
  steps.rmSync(layout.tmp, { recursive: true, force: true });
  steps.mkdirSync(layout.tmp, { recursive: true });
  const script = steps.runScript(vm);
  log(`starting ${script}`);
  // If the supervisor is killed outright, the kernel sends the run script SIGTERM, on which it stops QEMU and virtiofsd once started.
  const pgid = await run.start({ argv: ["setpriv", "--pdeathsig", "TERM", "--", script], cwd: layout.tmp, env: vmEnv(layout, shellDir, headless) });
  log(`VM process group: ${pgid}`);
}

/** Waits for the guest agent's socket and for the agent to answer; fails at once when signal is aborted. */
async function connectAgent(layout, signal) {
  await pollUntil(() => existsSync(layout.agentSocket), {
    timeoutMs: 300000,
    intervalMs: 100,
    what: `the guest agent socket ${layout.agentSocket}`,
    signal,
  });
  // Relative, as a unix socket path is limited to 107 bytes.
  const agent = await GuestAgent.connect(path.posix.relative(process.cwd(), layout.agentSocket));
  await agent.sync(300000, signal);
  return agent;
}

/**
 * Reports changed paths under a shared shell/ to onPath: from fs.watch on root (keeping paths under prefix), or
 * from stdin lines when the watching happens on the Windows side, where onEnd also runs when stdin ends.
 */
function watchChanges(changesOnStdin, root, onPath, onEnd) {
  if (changesOnStdin) {
    const lines = readline.createInterface({ input: process.stdin });
    lines.on("line", (line) => line && onPath(line));
    lines.on("close", onEnd);
    return () => lines.close();
  }
  const watcher = watch(root, { recursive: true }, (_event, name) => onPath(changedPath(name, "")));
  return () => watcher.close();
}

/**
 * Copies changed directories of the host's shell/ into the guest's copy through the guest agent, one guest command at a
 * time. A failure goes to onError; one that leaves the agent unusable goes to onFatal instead, and copying stops.
 */
export class GuestSync {
  #hostShell;
  #onError;
  #onFatal;
  #agent = null;
  #pending = [];
  #idle = Promise.resolve();
  #running = false;
  #dead = false;

  constructor(hostShell, onError, onFatal) {
    this.#hostShell = hostShell;
    this.#onError = onError;
    this.#onFatal = onFatal;
  }

  changed(rel) {
    this.#pending.push(syncDir(rel, (dir) => statSync(path.posix.join(this.#hostShell, dir), { throwIfNoEntry: false })?.isDirectory() ?? false));
    this.#run();
  }

  /** Starts copying with a full copy, which covers edits made before the agent answered. */
  attach(agent) {
    this.#agent = agent;
    this.#pending.push(".");
    this.#run();
  }

  /** Resolves once no copy is running or waiting. */
  idle() {
    return this.#idle;
  }

  #run() {
    if (this.#running || this.#dead || this.#agent === null) return;
    this.#running = true;
    this.#idle = this.#drain();
  }

  async #drain() {
    while (this.#pending.length > 0 && !this.#dead) {
      const dirs = this.#pending.splice(0);
      try {
        const result = await this.#agent.exec(guestRoot(`${guestSyncCommand(dirs)} 2>&1`));
        if (result.code !== 0) throw new Error(`exited with ${result.code ?? result.signal}: ${result.stdout}`);
      } catch (error) {
        const failure = new Error(`copying ${dirs.join(", ")} of shell/ into the guest failed: ${error.message}`);
        if (this.#agent.broken) {
          this.#dead = true;
          this.#onFatal(failure);
        } else {
          this.#onError(failure);
        }
      }
    }
    this.#running = false;
  }
}

function describe(layout) {
  log(`VM files: ${layout.dir}`);
  log(`  disk image: ${layout.disk}`);
  log(`  sockets and temporary files: ${layout.tmp} (guest agent: ${layout.agentSocket})`);
  log("  TCP ports: none; the host reaches the guest only through the guest agent socket, and the VM network is QEMU user-mode NAT without forwarded ports");
}

/**
 * Runs the preview with a window until the window is closed, the user presses Ctrl+C or stdin ends; returns the exit
 * code. steps replaces the file system steps before the VM starts.
 */
export function preview(vm, worktree, changesOnStdin, steps = {}) {
  const layout = vmLayout(worktree, "preview");
  const hostShell = path.posix.join(worktree, "shell");
  return withVm(layout, "preview", async (run) => {
    const io = { ...STEPS, ...steps };
    io.mkdirSync(layout.dir, { recursive: true });
    describe(layout);
    log(`config root in the guest: a copy of ${hostShell}, updated through the guest agent after each change`);
    log("close the QEMU window or press Ctrl+C to stop the VM");
    // A VM that exits with a failure without being stopped fails the preview.
    let stopped = false;
    const stop = () => {
      stopped = true;
      run.stop();
    };
    // A failure while the VM runs stops it; the first one fails the preview once the VM is gone.
    let failed = null;
    const fail = (error) => {
      failed ??= error;
      stop();
    };
    let unwatch;
    let agent;
    for (const signal of SIGNALS) process.on(signal, stop);
    try {
      const sync = new GuestSync(
        hostShell,
        (error) => logFailure(error.message),
        (error) => fail(new Error(`edits under shell/ can no longer reach the VM: ${error.message}`)),
      );
      unwatch = watchChanges(changesOnStdin, hostShell, (rel) => sync.changed(rel), stop);
      const vmGone = new AbortController();
      const exited = run.exited();
      exited.then(
        (code) => vmGone.abort(new Error(`the VM exited with ${code}`)),
        (error) => vmGone.abort(error),
      );
      await startVm(run, vm, layout, hostShell, false, io);
      connectAgent(layout, vmGone.signal).then(
        (connected) => {
          agent = connected;
          sync.attach(agent);
          log("guest agent connected: QML edits under shell/ now apply on save");
        },
        (error) => {
          if (!vmGone.signal.aborted) fail(error);
        },
      );
      const code = await exited;
      log(`VM exited: ${code}`);
      if (failed) throw failed;
      if (code !== 0 && !stopped) throw new Error(`the VM exited with ${code}`);
      return code === 0 ? 0 : 1;
    } finally {
      unwatch?.();
      agent?.close();
      for (const signal of SIGNALS) process.off(signal, stop);
    }
  });
}

/**
 * Boots a fresh VM on a copy of shell/, checks the desktop, times one QML hot reload and shuts down; returns the exit
 * code. steps replaces the file system steps before the VM starts.
 */
export function selftest(vm, worktree, changesOnStdin, steps = {}) {
  const layout = vmLayout(worktree, "selftest");
  return withVm(layout, "selftest", async (run) => {
    const io = { ...STEPS, ...steps };
    io.rmSync(layout.dir, { recursive: true, force: true });
    io.mkdirSync(layout.dir, { recursive: true });
    cpSync(path.posix.join(worktree, "shell"), layout.shellCopy, { recursive: true });
    describe(layout);
    log(`shell/ copy: ${layout.shellCopy}`);
    const failure = new AbortController();
    const interrupt = () => failure.abort(new Error("interrupted"));
    const signal = failure.signal;
    let unwatch;
    let agent;
    for (const name of SIGNALS) process.on(name, interrupt);
    try {
      const sync = new GuestSync(
        layout.shellCopy,
        (error) => failure.abort(error),
        (error) => failure.abort(error),
      );
      unwatch = watchChanges(changesOnStdin, layout.shellCopy, (rel) => sync.changed(rel), interrupt);
      let code = null;
      let shuttingDown = false;
      run.exited().then(
        (value) => {
          code = value;
          if (!shuttingDown) failure.abort(new Error(`the VM exited with ${value}`));
        },
        (error) => failure.abort(error),
      );
      await startVm(run, vm, layout, layout.shellCopy, true, io);
      const started = performance.now();
      agent = await connectAgent(layout, signal);
      sync.attach(agent);
      log(`guest agent answers after ${Math.round(performance.now() - started)} ms`);

      const guest = async (command) => {
        const result = await agent.exec(guestUser(USER, command), { signal });
        if (result.code !== 0) throw new Error(`${command} exited with ${result.code ?? result.signal} in the guest: ${result.stdout}`);
        return result.stdout;
      };

      const running = (scope) =>
        pollUntil(async () => oneLine(await guest(`systemctl ${scope}is-system-running || true`)) === "running", {
          timeoutMs: 300000,
          intervalMs: 500,
          what: `systemctl ${scope}is-system-running to report running`,
          signal,
        });
      await running("");
      const greeter = async (command) => {
        const result = await agent.exec(guestUser("greeter", command), { signal });
        if (result.code !== 0) throw new Error(`${command} exited with ${result.code ?? result.signal} in the guest as greeter: ${result.stdout}`);
        return result.stdout;
      };
      await pollUntil(async () => greeterReady(await greeter("ely-shell ipc -p /etc/ely/greeter call greeter state")), {
        timeoutMs: 300000,
        intervalMs: 500,
        what: "the login screen to take a password",
        signal,
      });
      await greeter(`wtype ${PASSWORD} -k Return`);
      log(`main flow: typed ${USER}'s password on the login screen`);
      await running("--user ");
      log("boot finished: the system and user service managers report running");
      const targets = await pollUntil(
        async () => {
          const found = ipcTargets(await guest("ely-shell ipc show"));
          return JSON.stringify(found) === JSON.stringify(TARGETS) && found;
        },
        { timeoutMs: 300000, intervalMs: 500, what: `qs ipc show to list exactly ${TARGETS.join(", ")}`, signal },
      );
      log(`main flow: qs ipc show lists ${targets.length} targets: ${targets.join(", ")}`);
      await pollUntil(async () => layerNamespaces(await guest("hyprctl -i 0 -j layers")).includes("ely-background"), {
        timeoutMs: 60000,
        intervalMs: 200,
        what: "the ely-background layer",
        signal,
      });
      log("main flow: the ely-background layer is mapped");

      const monitors = JSON.parse(await guest("hyprctl -i 0 -j monitors")).map((monitor) => monitor.name);
      if (monitors.length !== 1) throw new Error(`expected one monitor, found ${JSON.stringify(monitors)}`);
      const pausedScreens = async () => {
        const output = await guest("ely-shell ipc call background pausedScreens");
        const line = oneLine(output);
        if (line === null) throw new Error(`background pausedScreens printed ${JSON.stringify(output)}`);
        return line;
      };
      const before = await pausedScreens();
      if (before !== "") throw new Error(`the wallpaper drift is paused before the edit: ${JSON.stringify(before)}`);

      const file = path.posix.join(layout.shellCopy, "modules", "background", "Background.qml");
      // Same length and same mtime as the file before: the edit can only reach the guest by its content.
      const { atime, mtime } = statSync(file);
      const reload = async (label, from, to, expected) => {
        if (from.length !== to.length) throw new Error(`the edit ${from} -> ${to} changes the length of ${file}`);
        const edited = replaceOnce(readFileSync(file, "utf8"), `property bool paused: ${from}`, `property bool paused: ${to}`, file);
        const written = performance.now();
        writeFileSync(file, edited);
        utimesSync(file, atime, mtime);
        await pollUntil(async () => (await pausedScreens()) === expected, {
          timeoutMs: RELOAD_TIMEOUT_MS,
          intervalMs: 20,
          what: `background pausedScreens to read ${JSON.stringify(expected)} after the ${label}`,
          signal,
        });
        const ms = Math.round(performance.now() - written);
        log(`QML hot reload, ${label}: ${ms} ms from writing modules/background/Background.qml (paused: ${from} -> ${to}) to IPC reading the new value`);
      };
      // The first reload of a Quickshell process also loads its reload notice's icons, which is slow over the VM's shared /nix/store.
      await reload("first (warm-up)", "false", " true", monitors[0]);
      await reload("second", " true", "false", "");

      shuttingDown = true;
      agent.send("guest-shutdown");
      await pollUntil(() => code !== null, { timeoutMs: 120000, intervalMs: 100, what: "the VM to power off", signal });
      if (code !== 0) throw new Error(`the VM exited with ${code} after shutdown`);
      log("the VM powered off");
      log("selftest: ok");
      return 0;
    } finally {
      unwatch?.();
      agent?.close();
      for (const name of SIGNALS) process.off(name, interrupt);
    }
  });
}
