// The Linux side of tools/preview.mjs: starts the preview VM from its run script, keeps the guest's copy of shell/ in step, and the self-test.
import { spawn } from "node:child_process";
import { cpSync, existsSync, mkdirSync, openSync, readdirSync, readFileSync, rmSync, statSync, watch, writeFileSync } from "node:fs";
import path from "node:path";
import { performance } from "node:perf_hooks";
import readline from "node:readline";
import { pollUntil } from "./poll.mjs";
import {
  changedPath,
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

const USER = "ely";
/** How long one QML reload may take before the self-test fails: a first reload passed 60 s with five VMs on a host at load 15. */
const RELOAD_TIMEOUT_MS = 180000;
const SIGNALS = ["SIGINT", "SIGTERM", "SIGHUP"];

function log(message) {
  console.log(`[preview] ${message}`);
}

function runScript(vm) {
  const bin = path.join(vm, "bin");
  const scripts = readdirSync(bin).filter((name) => /^run-.+-vm$/.test(name));
  if (scripts.length !== 1) throw new Error(`expected one run-*-vm script in ${bin}, found ${scripts.join(", ") || "none"}`);
  return path.join(bin, scripts[0]);
}

/** Starts the VM; stdio is "inherit" or a file descriptor that takes its output. Resolves `exited` with the exit code. */
function startVm(vm, layout, shellDir, headless, stdio) {
  rmSync(layout.tmp, { recursive: true, force: true });
  mkdirSync(layout.tmp, { recursive: true });
  const script = runScript(vm);
  log(`starting ${script}`);
  // If this process dies, the kernel sends the run script SIGTERM, on which it stops QEMU and virtiofsd: no VM outlives this tool.
  const child = spawn("setpriv", ["--pdeathsig", "TERM", "--", script], {
    env: { ...process.env, ...vmEnv(layout, shellDir, headless) },
    stdio: ["ignore", stdio, stdio],
  });
  const exited = new Promise((resolve, reject) => {
    child.once("error", reject);
    child.once("exit", (code, signal) => resolve(code ?? `signal ${signal}`));
  });
  return { child, exited };
}

/** Waits for the guest agent's socket and for the agent to answer; fails at once when signal is aborted. */
async function connectAgent(layout, signal) {
  await pollUntil(() => existsSync(layout.agentSocket), {
    timeoutMs: 300000,
    intervalMs: 100,
    what: `the guest agent socket ${layout.agentSocket}`,
    signal,
  });
  const agent = await GuestAgent.connect(layout.agentSocket);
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

/** Copies changed directories of the host's shell/ into the guest's copy through the guest agent, one guest command at a time. */
class GuestSync {
  #hostShell;
  #onError;
  #agent = null;
  #pending = [];
  #running = false;

  constructor(hostShell, onError) {
    this.#hostShell = hostShell;
    this.#onError = onError;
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

  async #run() {
    if (this.#running || this.#agent === null || this.#pending.length === 0) return;
    this.#running = true;
    const dirs = this.#pending.splice(0);
    try {
      const result = await this.#agent.exec(guestRoot(`${guestSyncCommand(dirs)} 2>&1`));
      if (result.code !== 0) throw new Error(`exited with ${result.code ?? result.signal}: ${result.stdout}`);
    } catch (error) {
      this.#onError(new Error(`copying ${dirs.join(", ")} of shell/ into the guest failed: ${error.message}`));
    }
    this.#running = false;
    this.#run();
  }
}

function describe(layout) {
  log(`VM files: ${layout.dir}`);
  log(`  disk image: ${layout.disk}`);
  log(`  sockets and temporary files: ${layout.tmp} (guest agent: ${layout.agentSocket})`);
  log("  TCP ports: none; the host reaches the guest only through the guest agent socket, and the VM network is QEMU user-mode NAT without forwarded ports");
}

/** Runs the preview with a window until the window is closed, the user presses Ctrl+C or stdin ends; returns the exit code. */
export async function preview(vm, worktree, changesOnStdin) {
  const layout = vmLayout(worktree, "preview");
  const hostShell = path.posix.join(worktree, "shell");
  mkdirSync(layout.dir, { recursive: true });
  describe(layout);
  log(`config root in the guest: a copy of ${hostShell}, updated through the guest agent after each change`);
  log("close the QEMU window or press Ctrl+C to stop the VM");
  const { child, exited } = startVm(vm, layout, hostShell, false, "inherit");
  let failed = false;
  const stop = () => child.kill("SIGTERM");
  for (const signal of SIGNALS) process.on(signal, stop);
  const sync = new GuestSync(hostShell, (error) => log(error.message));
  const unwatch = watchChanges(changesOnStdin, hostShell, (rel) => sync.changed(rel), stop);
  const vmGone = new AbortController();
  exited.then((code) => vmGone.abort(new Error(`the VM exited with ${code}`)));
  let agent;
  connectAgent(layout, vmGone.signal).then(
    (connected) => {
      agent = connected;
      sync.attach(agent);
      log("guest agent connected: QML edits under shell/ now apply on save");
    },
    (error) => {
      if (vmGone.signal.aborted) return;
      failed = true;
      log(`stopping the VM: ${error.message}`);
      stop();
    },
  );
  const code = await exited;
  unwatch();
  agent?.close();
  for (const signal of SIGNALS) process.off(signal, stop);
  log(`VM exited: ${code}`);
  return code === 0 && !failed ? 0 : 1;
}

/** Boots a fresh VM on a copy of shell/, checks the desktop, times one QML hot reload and shuts down; returns the exit code. */
export async function selftest(vm, worktree, changesOnStdin) {
  const layout = vmLayout(worktree, "selftest");
  rmSync(layout.dir, { recursive: true, force: true });
  mkdirSync(layout.dir, { recursive: true });
  cpSync(path.posix.join(worktree, "shell"), layout.shellCopy, { recursive: true });
  describe(layout);
  log(`shell/ copy: ${layout.shellCopy}; QEMU output: ${layout.log}`);
  const failure = new AbortController();
  const interrupt = () => failure.abort(new Error("interrupted"));
  for (const signal of SIGNALS) process.on(signal, interrupt);
  const sync = new GuestSync(layout.shellCopy, (error) => failure.abort(error));
  const unwatch = watchChanges(changesOnStdin, layout.shellCopy, (rel) => sync.changed(rel), interrupt);
  const { child, exited } = startVm(vm, layout, layout.shellCopy, true, openSync(layout.log, "w"));
  let code = null;
  let shuttingDown = false;
  exited.then((value) => {
    code = value;
    if (!shuttingDown) failure.abort(new Error(`the VM exited with ${value}`));
  });
  const signal = failure.signal;
  let agent;
  try {
    const started = performance.now();
    agent = await connectAgent(layout, signal);
    sync.attach(agent);
    log(`guest agent answers after ${Math.round(performance.now() - started)} ms`);

    const guest = async (command) => {
      const result = await agent.exec(guestUser(USER, command), { signal });
      if (result.code !== 0) throw new Error(`${command} exited with ${result.code ?? result.signal} in the guest: ${result.stdout}`);
      return result.stdout;
    };

    for (const scope of ["", "--user "]) {
      await pollUntil(async () => oneLine(await guest(`systemctl ${scope}is-system-running || true`)) === "running", {
        timeoutMs: 300000,
        intervalMs: 500,
        what: `systemctl ${scope}is-system-running to report running`,
        signal,
      });
    }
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
    const reload = async (label, from, to, expected) => {
      const edited = replaceOnce(readFileSync(file, "utf8"), `property bool paused: ${from}`, `property bool paused: ${to}`, file);
      const written = performance.now();
      writeFileSync(file, edited);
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
    await reload("first (warm-up)", "false", "true", monitors[0]);
    await reload("second", "true", "false", "");

    shuttingDown = true;
    agent.send("guest-shutdown");
    await pollUntil(() => code !== null, { timeoutMs: 120000, intervalMs: 100, what: "the VM to power off", signal });
    if (code !== 0) throw new Error(`the VM exited with ${code} after shutdown`);
    log("the VM powered off");
    log("selftest: ok");
    return 0;
  } catch (error) {
    log(`selftest: FAIL: ${error.message}`);
    log(`QEMU output: ${layout.log}`);
    if (code === null) {
      child.kill("SIGTERM");
      log(`VM stopped: ${await exited}`);
    }
    return 1;
  } finally {
    unwatch();
    agent?.close();
    for (const name of SIGNALS) process.off(name, interrupt);
  }
}
