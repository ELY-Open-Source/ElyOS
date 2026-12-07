// The Linux side of tools/preview.mjs: starts the preview VM from its run script, keeps the guest's copy of shell/ in step, and the self-test.
import { spawn } from "node:child_process";
import { cpSync, existsSync, mkdirSync, readdirSync, readFileSync, rmSync, statSync, utimesSync, watch, writeFileSync } from "node:fs";
import path from "node:path";
import { performance } from "node:perf_hooks";
import readline from "node:readline";
import { pollUntil } from "./poll.mjs";
import {
  CONFIG_DIRS,
  changedPath,
  FLAKE_SOURCES,
  guestRoot,
  guestSyncCommand,
  guestUser,
  ipcTargets,
  layerNamespaces,
  OutputTail,
  oneLine,
  parseChangeLine,
  Rebuilds,
  replaceOnce,
  shellQuote,
  syncDir,
  TARGETS,
  TOPLEVEL_ATTR,
  vmEnv,
  vmLayout,
} from "./preview.mjs";
import { GuestAgent } from "./qga.mjs";
import { supervise } from "./vm-supervisor.mjs";

const USER = "ely";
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
 * Reports changed paths under a shared shell/ to on.shell and, when configRoot is given, changes under its CONFIG_DIRS
 * to on.config: from fs.watch on root and configRoot, or from stdin lines when the watching happens on the Windows
 * side, where on.end also runs when stdin ends and on.error gets a line that is not a change line.
 */
function watchChanges(changesOnStdin, root, configRoot, on) {
  if (changesOnStdin) {
    const lines = readline.createInterface({ input: process.stdin });
    lines.on("line", (line) => {
      if (!line) return;
      let change;
      try {
        change = parseChangeLine(line);
      } catch (error) {
        return on.error(error);
      }
      if (change.kind === "shell") on.shell(change.rel);
      else if (configRoot !== null) on.config(change.rel);
    });
    lines.on("close", on.end);
    return () => lines.close();
  }
  const watchers = [];
  const close = () => {
    for (const watcher of watchers) watcher.close();
  };
  try {
    watchers.push(watch(root, { recursive: true }, (_event, name) => on.shell(changedPath(name, ""))));
    if (configRoot !== null) {
      for (const dir of CONFIG_DIRS) {
        watchers.push(watch(path.posix.join(configRoot, dir), { recursive: true }, (_event, name) => on.config(path.posix.join(dir, changedPath(name, "")))));
      }
    }
  } catch (error) {
    close();
    throw error;
  }
  return close;
}

/** How much of a failed rebuild's nix output is kept and shown: a failed build prints at most nix's log-lines (25) of its log, and an evaluation error some trace lines. */
const BUILD_TAIL_BYTES = 16384;
const BUILD_TAIL_LINES = 60;
/** The most a successful build may print on stdout: its one store path. */
const BUILD_STDOUT_MAX_BYTES = 4096;

/**
 * Builds the system of the flake in directory flake after prepare() has filled it, with command (nix, or a stand-in in
 * tests). Its stdout and stderr are pipes into this process, never the terminal: stdout holds the store path, and of
 * stderr only an OutputTail is kept. Returns {result, cancel} for Rebuilds; cancel() sends the build SIGTERM.
 */
export function buildSystem({ flake, prepare, command = "nix" }) {
  try {
    prepare();
  } catch (error) {
    return { result: Promise.resolve({ ok: false, lines: [`preparing ${flake}: ${error.message}`] }), cancel: () => {} };
  }
  const child = spawn(command, ["build", "--no-link", "--print-out-paths", "--no-update-lock-file", `path:${flake}#${TOPLEVEL_ATTR}`], { stdio: ["ignore", "pipe", "pipe"] });
  const tail = new OutputTail(BUILD_TAIL_BYTES, BUILD_TAIL_LINES);
  let stdout = "";
  child.stdout?.on("data", (chunk) => {
    if (stdout.length <= BUILD_STDOUT_MAX_BYTES) stdout += chunk;
  });
  child.stderr?.on("data", (chunk) => tail.push(chunk));
  const result = new Promise((resolve) => {
    child.once("error", (error) => resolve({ ok: false, lines: [`${command}: ${error.message}`] }));
    child.once("close", (code, signal) => {
      const built = oneLine(stdout);
      if (code === 0 && built !== null && built.startsWith("/nix/store/")) resolve({ ok: true, path: built });
      else resolve({ ok: false, lines: [...tail.lines(), `${command} build exited with ${code ?? `signal ${signal}`}${code === 0 ? ` and printed ${JSON.stringify(stdout.slice(0, 200))}` : ""}`] });
    });
  });
  return { result, cancel: () => child.kill("SIGTERM") };
}

/** Copies FLAKE_SOURCES of worktree into flake, replacing what was there. */
function copyFlake(worktree, flake) {
  rmSync(flake, { recursive: true, force: true });
  for (const name of FLAKE_SOURCES) cpSync(path.posix.join(worktree, name), path.posix.join(flake, name), { recursive: true });
}

/** The system path the guest runs, from /run/current-system. */
async function currentSystem(agent, signal) {
  const result = await agent.exec(guestRoot("readlink -f /run/current-system"), { signal });
  const line = result.code === 0 ? oneLine(result.stdout) : null;
  if (line === null) throw new Error(`readlink -f /run/current-system exited with ${result.code ?? result.signal} in the guest: ${result.stdout}${result.stderr}`);
  return line;
}

/** How long switch-to-configuration may take in the guest: it restarts the units whose configuration changed. */
const SWITCH_TIMEOUT_MS = 300000;
/** The most of a failed guest command's output that is shown. */
const GUEST_OUTPUT_SHOWN = 4096;
const QUICKSHELL = "^[^ ]*/bin/quickshell( |$)";

/**
 * Switches the guest to the system at toplevel as `switch-to-configuration test` does, reloads Hyprland and restarts the
 * shell so that both read the new configuration. Returns false when the guest already runs toplevel.
 */
async function switchSystem(agent, toplevel, signal) {
  if ((await currentSystem(agent, signal)) === toplevel) return false;
  const run = async (argv, what, timeoutMs) => {
    const result = await agent.exec(argv, { signal, timeoutMs });
    const output = `${result.stdout}${result.stderr}`;
    if (result.code !== 0) throw new Error(`${what} exited with ${result.code ?? result.signal} in the guest: ${output.slice(-GUEST_OUTPUT_SHOWN)}`);
    return output;
  };
  await run(guestRoot(`${shellQuote(`${toplevel}/bin/switch-to-configuration`)} test 2>&1`), `${toplevel}/bin/switch-to-configuration test`, SWITCH_TIMEOUT_MS);
  await run(guestUser(USER, "hyprctl -i 0 reload"), "hyprctl reload");
  // The shell reads its tokens (Ely.Generated) from the system it started on.
  await run(guestUser(USER, `pkill -f ${shellQuote(QUICKSHELL)} || true`), "stopping the shell");
  await pollUntil(async () => (await agent.exec(guestRoot(`pgrep -f ${shellQuote(QUICKSHELL)}`), { signal })).code === 1, {
    timeoutMs: 60000,
    intervalMs: 100,
    what: "the old shell to exit",
    signal,
  });
  await run(guestUser(USER, `hyprctl -i 0 dispatch ${shellQuote('hl.dsp.exec_cmd("/run/current-system/sw/bin/ely-shell")')}`), "starting the shell");
  return true;
}

/** Writes why a rebuild failed, bounded by OutputTail, to stderr; the VM keeps its system. Returns the text written. */
function reportRebuildFailure(lines) {
  const text = [`rebuilding the system failed; the VM keeps its configuration. Last lines of nix's output:`, ...lines].join("\n[preview]   ");
  logFailure(text);
  return text;
}

/**
 * Switches the guest to each system that a rebuild produced, one switch at a time and only the latest waiting, once an
 * agent is attached. A failed switch goes to onError, or to onFatal when it left the agent unusable.
 */
export class SystemSwitch {
  #onError;
  #onFatal;
  #signal;
  #agent = null;
  #pending = null;
  #running = false;
  #dead = false;
  #idle = Promise.resolve();

  constructor(signal, onError, onFatal) {
    this.#signal = signal;
    this.#onError = onError;
    this.#onFatal = onFatal;
  }

  built(toplevel) {
    this.#pending = toplevel;
    this.#run();
  }

  attach(agent) {
    this.#agent = agent;
    this.#run();
  }

  /** Resolves once no switch is running or waiting. */
  idle() {
    return this.#idle;
  }

  #run() {
    if (this.#running || this.#dead || this.#agent === null || this.#pending === null) return;
    this.#running = true;
    this.#idle = this.#drain();
  }

  async #drain() {
    while (this.#pending !== null && !this.#dead) {
      const toplevel = this.#pending;
      this.#pending = null;
      const started = performance.now();
      try {
        const switched = await switchSystem(this.#agent, toplevel, this.#signal);
        log(switched ? `switched the VM to ${toplevel} in ${Math.round(performance.now() - started)} ms` : `the VM already runs ${toplevel}`);
      } catch (error) {
        const failure = new Error(`switching the VM to ${toplevel} failed: ${error.message}`);
        if (this.#agent.broken) {
          this.#dead = true;
          this.#onFatal(failure);
        } else this.#onError(failure);
      }
    }
    this.#running = false;
  }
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
    log(`changes under ${CONFIG_DIRS.join("/, ")}/ rebuild the system from a copy in ${layout.flakeCopy} and switch the VM to it`);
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
    let rebuilds;
    for (const signal of SIGNALS) process.on(signal, stop);
    try {
      const vmGone = new AbortController();
      const sync = new GuestSync(
        hostShell,
        (error) => logFailure(error.message),
        (error) => fail(new Error(`edits under shell/ can no longer reach the VM: ${error.message}`)),
      );
      const systems = new SystemSwitch(
        vmGone.signal,
        (error) => logFailure(error.message),
        (error) => fail(new Error(`configuration changes can no longer reach the VM: ${error.message}`)),
      );
      rebuilds = new Rebuilds(
        () => {
          log(`rebuilding the system from ${CONFIG_DIRS.join("/, ")}/`);
          return buildSystem({ flake: layout.flakeCopy, prepare: () => copyFlake(worktree, layout.flakeCopy) });
        },
        (result) => (result.ok ? systems.built(result.path) : reportRebuildFailure(result.lines)),
      );
      unwatch = watchChanges(changesOnStdin, hostShell, worktree, {
        shell: (rel) => sync.changed(rel),
        config: () => rebuilds.changed(),
        end: stop,
        error: fail,
      });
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
          systems.attach(agent);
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
      rebuilds?.close();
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
    copyFlake(worktree, layout.flakeCopy);
    describe(layout);
    log(`shell/ copy: ${layout.shellCopy}; copy of the flake that the system switch step edits and rebuilds: ${layout.flakeCopy}`);
    const failure = new AbortController();
    const interrupt = () => failure.abort(new Error("interrupted"));
    const signal = failure.signal;
    let unwatch;
    let agent;
    let rebuilds;
    for (const name of SIGNALS) process.on(name, interrupt);
    try {
      const sync = new GuestSync(
        layout.shellCopy,
        (error) => failure.abort(error),
        (error) => failure.abort(error),
      );
      unwatch = watchChanges(changesOnStdin, layout.shellCopy, null, { shell: (rel) => sync.changed(rel), end: interrupt, error: (error) => failure.abort(error) });
      const systems = new SystemSwitch(
        signal,
        (error) => failure.abort(error),
        (error) => failure.abort(error),
      );
      let rebuilt;
      rebuilds = new Rebuilds(
        () => buildSystem({ flake: layout.flakeCopy, prepare: () => {} }),
        (result) => rebuilt.resolve(result),
      );
      // Settles with promise, or fails once the self-test has failed or been interrupted.
      const unlessFailed = (promise) => {
        signal.throwIfAborted();
        return Promise.race([promise, new Promise((_, reject) => signal.addEventListener("abort", () => reject(signal.reason), { once: true }))]);
      };
      const rebuild = () => {
        rebuilt = Promise.withResolvers();
        rebuilds.changed();
        return unlessFailed(rebuilt.promise);
      };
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
      systems.attach(agent);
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

      const tokensFile = path.posix.join(layout.flakeCopy, "design", "tokens.json");
      const tokensText = readFileSync(tokensFile, "utf8");
      const tokens = JSON.parse(tokensText);
      const rounding = async () => JSON.parse(await guest("hyprctl -i 0 -j getoption decoration:rounding")).int;
      const initial = { system: await currentSystem(agent, signal), rounding: await rounding() };
      if (initial.rounding !== tokens.radius.xl) throw new Error(`decoration:rounding is ${initial.rounding} before the switch, expected radius.xl ${tokens.radius.xl}`);
      const rounder = tokens.radius.xl + 4;
      tokens.radius.xl = rounder;
      let written = performance.now();
      writeFileSync(tokensFile, `${JSON.stringify(tokens, null, 2)}\n`);
      const built = await rebuild();
      if (!built.ok) throw new Error(`rebuilding with radius.xl ${rounder} failed:\n${built.lines.join("\n")}`);
      log(`built ${built.path} ${Math.round(performance.now() - written)} ms after writing design/tokens.json (radius.xl: ${initial.rounding} -> ${rounder})`);
      systems.built(built.path);
      await unlessFailed(systems.idle());
      await pollUntil(async () => (await rounding()) === rounder, { timeoutMs: 60000, intervalMs: 200, what: `decoration:rounding to read ${rounder}`, signal });
      const switched = await currentSystem(agent, signal);
      if (switched !== built.path || switched === initial.system) throw new Error(`the guest runs ${switched} after the switch; before it ran ${initial.system}, the rebuild built ${built.path}`);
      await pollUntil(async () => oneLine(await guest("ely-shell ipc call background token radius.xl")) === String(rounder), {
        timeoutMs: 120000,
        intervalMs: 500,
        what: `the restarted shell to read radius.xl ${rounder}`,
        signal,
      });
      log(`config switch: ${Math.round(performance.now() - written)} ms from writing design/tokens.json to hyprctl reading decoration:rounding ${rounder} and the restarted shell reading radius.xl ${rounder}; system ${initial.system} -> ${switched}`);

      written = performance.now();
      writeFileSync(tokensFile, replaceOnce(tokensText, '"radius": {', '"radius": {,', tokensFile));
      const broken = await rebuild();
      if (broken.ok) throw new Error(`a rebuild with a syntax error in design/tokens.json built ${broken.path}`);
      const printed = reportRebuildFailure(broken.lines);
      if (!/error/.test(printed)) throw new Error(`the failed rebuild printed no error: ${printed}`);
      const kept = { system: await currentSystem(agent, signal), rounding: await rounding() };
      if (kept.system !== switched || kept.rounding !== rounder) throw new Error(`after the failed rebuild the guest runs ${kept.system} with decoration:rounding ${kept.rounding}, expected ${switched} with ${rounder}`);
      log(`config switch with a syntax error: the rebuild failed ${Math.round(performance.now() - written)} ms after writing design/tokens.json, its error was printed (${broken.lines.length} lines), and the VM kept ${kept.system} with decoration:rounding ${kept.rounding}`);

      shuttingDown = true;
      agent.send("guest-shutdown");
      await pollUntil(() => code !== null, { timeoutMs: 120000, intervalMs: 100, what: "the VM to power off", signal });
      if (code !== 0) throw new Error(`the VM exited with ${code} after shutdown`);
      log("the VM powered off");
      log("selftest: ok");
      return 0;
    } finally {
      unwatch?.();
      rebuilds?.close();
      agent?.close();
      for (const name of SIGNALS) process.off(name, interrupt);
    }
  });
}
