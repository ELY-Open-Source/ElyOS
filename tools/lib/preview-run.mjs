// The Linux side of tools/preview.mjs: starts the preview VM from its run script, keeps the guest's copy of shell/ in step, and the self-test.
import { closeSync, cpSync, existsSync, fstatSync, mkdirSync, openSync, readdirSync, readFileSync, readlinkSync, readSync, rmSync, statSync, symlinkSync, utimesSync, watch, writeFileSync } from "node:fs";
import path from "node:path";
import { performance } from "node:perf_hooks";
import readline from "node:readline";
import { pollUntil } from "./poll.mjs";
import {
  changedPath,
  greeterReady,
  changesOf,
  elyShellLaunch,
  guestRoot,
  guestSyncCommand,
  guestUser,
  ipcTargets,
  layerNamespaces,
  MAIN_SHELL_ROOT,
  mainShells,
  OutputTail,
  oneLine,
  parseChangeLine,
  parseProcesses,
  quickshellProcessesCommand,
  Rebuilds,
  replaceOnce,
  runsLaunch,
  SNAPSHOT_EXCLUDED,
  shellQuote,
  syncDir,
  TARGETS,
  REGISTRATION_ATTR,
  TOPLEVEL_ATTR,
  vmEnv,
  vmLayout,
} from "./preview.mjs";
import { GuestAgent } from "./qga.mjs";
import { conclusion, supervise } from "./vm-supervisor.mjs";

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
export const STEPS = { rmSync, mkdirSync, runScript };

/**
 * Runs body(run) while a VM supervisor holds layout.lock. However body ends, by returning, by throwing or after an
 * interrupt, the supervisor is then stopped and waited for, until it has exited or reported processes it cannot end.
 * The run fails when body threw, or when conclusion() finds a failure in all the supervisor reported, also one it reported
 * after the VM exited: then this writes every reason and where the VM's output is, once, and returns 1; else body's
 * exit code. Only then, so that no output that is slow to take it can delay freeing the lock. timeouts replaces how
 * long the supervisor waits on a process group after SIGTERM and after SIGKILL.
 */
export async function withVm(layout, mode, body, timeouts = {}) {
  log(`output of the VM and its supervisor: ${layout.log}`);
  let run;
  let code = 1;
  const reasons = [];
  try {
    run = supervise({ lock: layout.lock, busy: `another ${mode} of this worktree is running: ${layout.lock} is locked`, log: layout.log, ...timeouts });
    await run.locked();
    log(`locked ${layout.lock}`);
    code = await body(run);
  } catch (error) {
    reasons.push(error.message);
  }
  if (run) {
    run.stop();
    // A failure body already gave, as one exited() threw, is not repeated.
    for (const reason of conclusion(await run.finished())) if (!reasons.some((given) => given.includes(reason))) reasons.push(reason);
  }
  if (reasons.length === 0) return code;
  await logFailure(`${mode}: FAIL: ${reasons.join("; ")}; see ${layout.log}`);
  return 1;
}

/**
 * Starts the VM under its supervisor. run.stop(), or this process ending in any way, makes the supervisor end every
 * process of the VM; run.exited() resolves after that.
 */
export async function startVm(run, vm, layout, shellDir, headless, steps) {
  steps.rmSync(layout.tmp, { recursive: true, force: true });
  steps.mkdirSync(layout.tmp, { recursive: true });
  const script = steps.runScript(vm);
  log(`starting ${script}`);
  // If the supervisor is killed outright, the kernel sends the run script SIGTERM, on which it stops QEMU and virtiofsd once started.
  const pgid = await run.start({ argv: ["setpriv", "--pdeathsig", "TERM", "--", script], cwd: layout.tmp, env: vmEnv(layout, shellDir, headless) });
  log(`VM process group: ${pgid}`);
}

/** Waits for the guest agent's socket and for the agent to answer; fails at once when signal is aborted. */
export async function connectAgent(layout, signal) {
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
 * Watches the worktree as changesOf sorts its changes: its top level, and each top-level directory that changesOf keeps,
 * those made later too, and one replaced, as by moving it away and making it anew; .git/ and KEPT_OUT, with the VM's
 * own files and the snapshot, are never watched. A watcher's error goes to on.error. Returns the function that closes every watcher.
 */
export function watchWorktree(worktree, on) {
  // By name: the watcher and the identity (dev:ino) of the directory it watches.
  const watchers = new Map();
  const close = () => {
    for (const { watcher } of watchers.values()) watcher.close();
  };
  const report = (rel) => {
    for (const change of changesOf(rel)) on[change.kind](change.rel);
  };
  const add = (name, recursive, onEvent, id = null) => {
    const watcher = watch(path.posix.join(worktree, name), { recursive }, onEvent);
    watcher.on("error", on.error);
    watchers.set(name, { watcher, id });
  };
  const topLevel = (name) => {
    if (name === "." || changesOf(name).length === 0) return;
    try {
      const stats = statSync(path.posix.join(worktree, name), { throwIfNoEntry: false });
      const id = stats?.isDirectory() ? `${stats.dev}:${stats.ino}` : null;
      const old = watchers.get(name);
      if ((old?.id ?? null) === id) return;
      old?.watcher.close();
      watchers.delete(name);
      if (id !== null) add(name, true, (_event, file) => report(path.posix.join(name, changedPath(file, ""))), id);
    } catch (error) {
      // Removed again before it could be watched.
      if (error.code !== "ENOENT") on.error(error);
    }
  };
  try {
    add("", false, (_event, file) => {
      const rel = changedPath(file, "");
      report(rel);
      topLevel(rel);
    });
    for (const entry of readdirSync(worktree, { withFileTypes: true })) topLevel(entry.name);
  } catch (error) {
    close();
    throw error;
  }
  return close;
}

/**
 * Reports edits under shell/ to on.shell and, for a preview, the worktree's other changes to on.config, as changesOf
 * sorts them: from stdin lines when the watching happens on the Windows side, where on.end runs when stdin ends and
 * on.error gets a line that is not a change line; else from fs.watch on worktree, or on shellDir alone when worktree is
 * null. Returns the function that stops reporting.
 */
function watchChanges(changesOnStdin, { shellDir, worktree }, on) {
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
      else if (worktree !== null) on.config(change.rel);
    });
    lines.on("close", on.end);
    return () => lines.close();
  }
  if (worktree !== null) return watchWorktree(worktree, on);
  const watcher = watch(shellDir, { recursive: true }, (_event, name) => on.shell(changedPath(name, "")));
  watcher.on("error", on.error);
  return () => watcher.close();
}

/** How much of a failed rebuild's nix output is kept and shown: a failed build prints at most nix's log-lines (25) of its log, and an evaluation error some trace lines. */
const BUILD_TAIL_BYTES = 16384;
const BUILD_TAIL_LINES = 60;
/** The most a successful build may print on stdout: its one store path. */
const BUILD_STDOUT_MAX_BYTES = 4096;

/** The first maxBytes bytes of file, or its last ones when fromEnd. */
function readBytes(file, maxBytes, fromEnd) {
  const fd = openSync(file, "r");
  try {
    const size = fstatSync(fd).size;
    const buffer = Buffer.alloc(Math.min(size, maxBytes));
    const read = readSync(fd, buffer, 0, buffer.length, fromEnd ? size - buffer.length : 0);
    return buffer.subarray(0, read);
  } finally {
    closeSync(fd);
  }
}

/**
 * Builds the system of the flake in directory flake after prepare() has filled it, with command (nix, or a stand-in in
 * tests), which the VM supervisor of run starts in a process group of its own, under its lock. Its stdout and stderr go
 * to the files output.stdout and output.stderr, never the terminal: stdout holds the store path, and of stderr only an
 * OutputTail is read. The result comes once none of the group's processes is left: the supervisor ends what nix leaves
 * behind as it ends the VM's processes. cancel() has it end the whole group so and resolves with the result. Should this
 * process end in any way, the supervisor ends the group, and keeps the lock until it is gone.
 */
export function buildSystem({ run, flake, output, prepare, command = ["nix"] }) {
  try {
    prepare();
  } catch (error) {
    const result = Promise.resolve({ ok: false, lines: [`preparing ${flake}: ${error.message}`] });
    return { result, cancel: () => result };
  }
  const name = command.join(" ");
  const argv = [...command, "build", "--no-link", "--print-out-paths", "--no-update-lock-file", `path:${flake}#${TOPLEVEL_ATTR}`, `path:${flake}#${REGISTRATION_ATTR}`];
  const result = run.rebuild({ argv, ...output }).then(({ code, error }) => {
    if (error !== undefined) return { ok: false, lines: [`${name}: ${error}`] };
    let stdout;
    const tail = new OutputTail(BUILD_TAIL_BYTES, BUILD_TAIL_LINES);
    try {
      stdout = readBytes(output.stdout, BUILD_STDOUT_MAX_BYTES, false).toString("utf8");
      tail.push(readBytes(output.stderr, BUILD_TAIL_BYTES + 1, true));
    } catch (failure) {
      return { ok: false, lines: [`reading the output of ${name} build, which exited with ${code}: ${failure.message}`] };
    }
    const built = stdout.endsWith("\n") ? stdout.slice(0, -1).split("\n") : [];
    if (code === 0 && built.length === 2 && built.every((line) => line.startsWith("/nix/store/"))) return { ok: true, path: built[0], registration: built[1] };
    return { ok: false, lines: [...tail.lines(), `${name} build exited with ${code}${code === 0 ? ` and printed ${JSON.stringify(stdout.slice(0, 200))}` : ""}`] };
  });
  return {
    result,
    cancel: () => {
      run.cancelRebuild();
      return result;
    },
  };
}

/** Copies worktree into snapshot, replacing what was there: every top-level entry but SNAPSHOT_EXCLUDED, untracked files too, symlinks as they are. */
export function copySnapshot(worktree, snapshot) {
  rmSync(snapshot, { recursive: true, force: true });
  mkdirSync(snapshot, { recursive: true });
  for (const entry of readdirSync(worktree, { withFileTypes: true })) {
    if (SNAPSHOT_EXCLUDED.includes(entry.name)) continue;
    const [from, to] = [path.posix.join(worktree, entry.name), path.posix.join(snapshot, entry.name)];
    // cpSync fails on a link given to it whose target is gone, as result once its store path is collected.
    if (entry.isSymbolicLink()) symlinkSync(readlinkSync(from), to);
    else cpSync(from, to, { recursive: true, verbatimSymlinks: true });
  }
}

/** How long switch-to-configuration may take in the guest: it restarts the units whose configuration changed. */
const SWITCH_TIMEOUT_MS = 300000;
/** How long a main shell may take to exit, or to start. */
const SHELL_TIMEOUT_MS = 60000;
/** The most of a failed guest command's output that is shown. */
const GUEST_OUTPUT_SHOWN = 4096;
/** The Hyprland config of the session, which home-manager relinks on system switches (modules/home/hyprland.nix). */
const HYPRLAND_CONFIG = "/home/ely/.config/hypr/hyprland.lua";
/** Lua global that names the config Hyprland last loaded on a switch; a reload of any kind clears it. */
const HYPRLAND_MARKER = "ely_preview_config";

/** Reads, through agent, what a switch checks: the system, Hyprland's config and the main shells of Hyprland instance 0. */
function guestDesktop(agent, signal) {
  const output = async (argv, what, timeoutMs) => {
    const result = await agent.exec(argv, { signal, timeoutMs });
    if (result.code !== 0) throw new Error(`${what} exited with ${result.code ?? result.signal} in the guest: ${`${result.stdout}${result.stderr ?? ""}`.slice(-GUEST_OUTPUT_SHOWN)}`);
    return result.stdout;
  };
  const line = async (argv, what) => {
    const text = await output(argv, what);
    const value = oneLine(text);
    if (value === null) throw new Error(`${what} printed ${JSON.stringify(text.slice(0, GUEST_OUTPUT_SHOWN))}`);
    return value;
  };
  return {
    output,
    system: () => line(guestRoot("readlink -f /run/current-system"), "readlink -f /run/current-system"),
    hyprlandConfig: () => line(guestRoot(`readlink -f ${HYPRLAND_CONFIG}`), `readlink -f ${HYPRLAND_CONFIG}`),
    /** The config the marker names, or "nil" when Hyprland has loaded one since or never got the marker. */
    hyprlandLoaded: () => line(guestUser(USER, `hyprctl -i 0 repl ${shellQuote(`return ${HYPRLAND_MARKER}`)}`), "hyprctl repl"),
    launch: async (toplevel) => elyShellLaunch(await output(guestRoot(`cat ${shellQuote(`${toplevel}/sw/bin/ely-shell`)}`), `reading ${toplevel}/sw/bin/ely-shell`)),
    signature: async () => {
      const instances = JSON.parse(await output(guestUser(USER, "hyprctl -j instances"), "hyprctl instances"));
      if (instances.length === 0) throw new Error("no Hyprland instance runs in the guest");
      return instances[0].instance;
    },
    shells: async (signature) => mainShells(parseProcesses(await output(guestRoot(quickshellProcessesCommand(USER)), "listing the Quickshell processes")), signature),
  };
}

/**
 * Brings the guest to the system at toplevel, step by step, doing only the steps not yet done: the system runs (as
 * `switch-to-configuration test` activates it), Hyprland instance 0 has loaded its config, and exactly one main shell of
 * that instance runs from its ely-shell. Only that instance's main shells are ended: other Quickshell processes, as a
 * lock screen with its own config root, keep running. A failed step throws; asking again resumes at the first step not
 * done. The system step is done only when activation.last, the last system whose switch-to-configuration exited with 0
 * (at first the one the guest booted), is toplevel and /run/current-system is too: an activation with a failed step
 * updates /run/current-system and exits with another code. Returns the steps done.
 */
async function reachSystem(agent, { toplevel, registration }, signal, activation) {
  const desktop = guestDesktop(agent, signal);
  const done = [];
  const current = await desktop.system();
  if (activation.last === undefined) activation.last = current;
  if (activation.last !== toplevel || current !== toplevel) {
    activation.last = null;
    // The host built the closure into the store the guest mounts; activation (home-manager's gcroot) needs it valid in the guest's database too.
    await desktop.output(guestRoot(`nix-store --load-db < ${shellQuote(`${registration}/registration`)} 2>&1`), `loading the registration of ${toplevel}`);
    await desktop.output(guestRoot(`${shellQuote(`${toplevel}/bin/switch-to-configuration`)} test 2>&1`), `${toplevel}/bin/switch-to-configuration test`, SWITCH_TIMEOUT_MS);
    const now = await desktop.system();
    if (now !== toplevel) throw new Error(`/run/current-system is ${now} after switch-to-configuration test of ${toplevel}`);
    activation.last = toplevel;
    done.push("activated the system");
  }
  const config = await desktop.hyprlandConfig();
  if ((await desktop.hyprlandLoaded()) !== config) {
    await desktop.output(guestUser(USER, "hyprctl -i 0 reload"), "hyprctl reload");
    const errors = JSON.parse(await desktop.output(guestUser(USER, "hyprctl -i 0 -j configerrors"), "hyprctl configerrors")).filter(Boolean);
    if (errors.length) throw new Error(`Hyprland reports errors in ${config}: ${errors.join("; ")}`);
    await desktop.output(guestUser(USER, `hyprctl -i 0 eval ${shellQuote(`${HYPRLAND_MARKER} = ${JSON.stringify(config)}`)}`), "hyprctl eval");
    const loaded = await desktop.hyprlandLoaded();
    if (loaded !== config) throw new Error(`Hyprland names ${loaded} as its config after reloading ${config}`);
    done.push("reloaded Hyprland");
  }
  // The shell reads its tokens (Ely.Generated) from the ely-shell it started from.
  const launch = await desktop.launch(toplevel);
  const signature = await desktop.signature();
  const before = await desktop.shells(signature);
  if (before.length !== 1 || !runsLaunch(before[0], launch)) {
    const pids = before.map((shell) => shell.pid);
    if (pids.length) {
      // Its exit code only says whether one had exited already; the wait below checks that all are gone.
      await agent.exec(guestRoot(`kill -TERM ${pids.join(" ")}`), { signal });
      await pollUntil(async () => !(await desktop.shells(signature)).some((shell) => pids.includes(shell.pid)), {
        timeoutMs: SHELL_TIMEOUT_MS,
        intervalMs: 100,
        what: `the main shell (pid ${pids.join(", ")}) to exit`,
        signal,
      });
    }
    await desktop.output(guestUser(USER, `hyprctl -i 0 dispatch ${shellQuote('hl.dsp.exec_cmd("/run/current-system/sw/bin/ely-shell")')}`), "starting the shell");
    await pollUntil(
      async () => {
        const now = await desktop.shells(signature);
        return now.length === 1 && runsLaunch(now[0], launch);
      },
      { timeoutMs: SHELL_TIMEOUT_MS, intervalMs: 100, what: `one main shell (${MAIN_SHELL_ROOT}) started by ${toplevel}/sw/bin/ely-shell`, signal },
    );
    done.push("restarted the shell");
  }
  return done;
}

/** Writes why a rebuild failed, bounded by OutputTail, to stderr; the VM keeps its system. Returns the text written. */
function reportRebuildFailure(lines) {
  const text = [`rebuilding the system failed; the VM keeps its configuration. Last lines of nix's output:`, ...lines].join("\n[preview]   ");
  logFailure(text);
  return text;
}

/**
 * Brings the guest to each system that a rebuild produced with reachSystem, one switch at a time and only the latest
 * waiting, once an agent is attached; a system built again resumes a switch to it that failed part way. A failed switch
 * goes to onError, or to onFatal when it left the agent unusable.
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
  // For reachSystem: the last system activated without a failure; undefined until the first switch reads the booted one.
  #activation = { last: undefined };

  constructor(signal, onError, onFatal) {
    this.#signal = signal;
    this.#onError = onError;
    this.#onFatal = onFatal;
  }

  built(toplevel, registration) {
    this.#pending = { toplevel, registration };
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
      const system = this.#pending;
      const { toplevel } = system;
      this.#pending = null;
      const started = performance.now();
      try {
        const done = await reachSystem(this.#agent, system, this.#signal, this.#activation);
        log(
          done.length
            ? `switched the VM to ${toplevel} in ${Math.round(performance.now() - started)} ms: ${done.join(", ")}`
            : `the VM already runs ${toplevel}, with Hyprland and the main shell on its configuration`,
        );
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
 * code. steps replaces the file system steps before the VM starts, steps.rebuild the command of a rebuild, and
 * steps.timeouts the supervisor's for ending process groups.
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
    const rebuilds = new Rebuilds(
      () => {
        log(`rebuilding the system from a snapshot of ${worktree} in ${layout.flakeCopy}`);
        return buildSystem({ run, flake: layout.flakeCopy, output: { stdout: layout.rebuildStdout, stderr: layout.rebuildStderr }, prepare: () => copySnapshot(worktree, layout.flakeCopy), ...io.rebuild });
      },
      (result) => (result.ok ? systems.built(result.path, result.registration) : reportRebuildFailure(result.lines)),
    );
    let unwatch = () => {};
    // A VM that exits with a failure without being stopped fails the preview.
    let stopped = false;
    // Takes no more changes at once; the supervisor ends the VM's and a running rebuild's process groups, and releases the lock once both are gone.
    const stop = () => {
      stopped = true;
      unwatch();
      rebuilds.close();
      run.stop();
    };
    // A failure while the VM runs stops it; the first one fails the preview once the VM is gone.
    let failed = null;
    const fail = (error) => {
      failed ??= error;
      stop();
    };
    let agent;
    for (const signal of SIGNALS) process.on(signal, stop);
    try {
      const exited = run.exited();
      exited.then(
        (code) => vmGone.abort(new Error(`the VM exited with ${code}`)),
        (error) => vmGone.abort(error),
      );
      await startVm(run, vm, layout, hostShell, false, io);
      // Only now: the supervisor runs rebuilds once the VM has started.
      if (!stopped) {
        unwatch = watchChanges(changesOnStdin, { shellDir: hostShell, worktree }, {
          shell: (rel) => sync.changed(rel),
          config: () => rebuilds.changed(),
          end: stop,
          error: fail,
        });
        log(`changes under ${worktree} outside shell/, ${SNAPSHOT_EXCLUDED.join(", ")} rebuild the system from a snapshot in ${layout.flakeCopy} and switch the VM to it`);
      }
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
      unwatch();
      await rebuilds.close();
      agent?.close();
      for (const signal of SIGNALS) process.off(signal, stop);
    }
  }, steps.timeouts);
}

/**
 * Boots a fresh VM on a copy of shell/, checks the desktop, times two QML hot reloads, times a switch to a system rebuilt
 * from a snapshot of the worktree with another token, checks that a rebuild with a syntax error changes nothing, and shuts down; returns the exit
 * code. steps replaces the file system steps before the VM starts, steps.rebuild the command of a rebuild, and
 * steps.timeouts the supervisor's for ending process groups.
 */
export function selftest(vm, worktree, changesOnStdin, steps = {}) {
  const layout = vmLayout(worktree, "selftest");
  return withVm(layout, "selftest", async (run) => {
    const io = { ...STEPS, ...steps };
    io.rmSync(layout.dir, { recursive: true, force: true });
    io.mkdirSync(layout.dir, { recursive: true });
    cpSync(path.posix.join(worktree, "shell"), layout.shellCopy, { recursive: true });
    copySnapshot(worktree, layout.flakeCopy);
    describe(layout);
    log(`shell/ copy: ${layout.shellCopy}; snapshot of the worktree that the system switch step edits and rebuilds: ${layout.flakeCopy}`);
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
      unwatch = watchChanges(changesOnStdin, { shellDir: layout.shellCopy, worktree: null }, { shell: (rel) => sync.changed(rel), end: interrupt, error: (error) => failure.abort(error) });
      const systems = new SystemSwitch(
        signal,
        (error) => failure.abort(error),
        (error) => failure.abort(error),
      );
      let rebuilt;
      rebuilds = new Rebuilds(
        () => buildSystem({ run, flake: layout.flakeCopy, output: { stdout: layout.rebuildStdout, stderr: layout.rebuildStderr }, prepare: () => {}, ...io.rebuild }),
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
        const edited = replaceOnce(readFileSync(file, "utf8"), `property bool software: ${from}`, `property bool software: ${to}`, file);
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
        log(`QML hot reload, ${label}: ${ms} ms from writing modules/background/Background.qml (software: ${from} -> ${to}) to IPC reading the new value`);
      };
      // The first reload of a Quickshell process also loads its reload notice's icons, which is slow over the VM's shared /nix/store.
      await reload("first (warm-up)", "false", " true", monitors[0]);
      await reload("second", " true", "false", "");

      const tokensFile = path.posix.join(layout.flakeCopy, "design", "tokens.json");
      const tokensText = readFileSync(tokensFile, "utf8");
      const tokens = JSON.parse(tokensText);
      const desktop = guestDesktop(agent, signal);
      const quickshells = async () => parseProcesses(await desktop.output(guestRoot(quickshellProcessesCommand(USER)), "listing the Quickshell processes"));
      // What a switch brings the guest to: the system, Hyprland on its config, and one main shell of instance 0 from its ely-shell.
      const desktopState = async () => {
        const system = await desktop.system();
        const config = await desktop.hyprlandConfig();
        const shells = await desktop.shells(await desktop.signature());
        return { system, config, loaded: await desktop.hyprlandLoaded(), shells, runsSystem: shells.length === 1 && runsLaunch(shells[0], await desktop.launch(system)) };
      };
      const rounding = async () => JSON.parse(await guest("hyprctl -i 0 -j getoption decoration:rounding")).int;
      // Stands in for the lock screen of T14c: a Quickshell of the same user and Hyprland instance with a config root of its own.
      const lockRoot = "/tmp/ely-lock-stand-in";
      await guest(`mkdir -p ${lockRoot} && printf 'import Quickshell\\nShellRoot {}\\n' > ${lockRoot}/shell.qml && hyprctl -i 0 dispatch ${shellQuote(`hl.dsp.exec_cmd("/run/current-system/sw/bin/ely-shell --path ${lockRoot}")`)}`);
      const lockPid = await pollUntil(async () => (await quickshells()).find((process) => process.argv.includes(lockRoot))?.pid ?? false, {
        timeoutMs: SHELL_TIMEOUT_MS,
        intervalMs: 100,
        what: `the stand-in lock screen with --path ${lockRoot} to run`,
        signal,
      });
      const initial = { ...(await desktopState()), rounding: await rounding() };
      if (initial.rounding !== tokens.radius.xl) throw new Error(`decoration:rounding is ${initial.rounding} before the switch, expected radius.xl ${tokens.radius.xl}`);
      if (!initial.runsSystem) throw new Error(`before the switch the main shells are ${JSON.stringify(initial.shells)}, expected one from ${initial.system}`);
      const rounder = tokens.radius.xl + 4;
      tokens.radius.xl = rounder;
      let written = performance.now();
      writeFileSync(tokensFile, `${JSON.stringify(tokens, null, 2)}\n`);
      const built = await rebuild();
      if (!built.ok) throw new Error(`rebuilding with radius.xl ${rounder} failed:\n${built.lines.join("\n")}`);
      log(`built ${built.path} ${Math.round(performance.now() - written)} ms after writing design/tokens.json (radius.xl: ${initial.rounding} -> ${rounder})`);
      systems.built(built.path, built.registration);
      await unlessFailed(systems.idle());
      const switched = await desktopState();
      const problems = [
        switched.system !== built.path && `the guest runs ${switched.system}, not the rebuilt ${built.path}`,
        switched.config === initial.config && `${HYPRLAND_CONFIG} is still ${initial.config}`,
        switched.loaded !== switched.config && `Hyprland names ${switched.loaded} as loaded, not ${switched.config}`,
        !switched.runsSystem && `the main shells are ${JSON.stringify(switched.shells)}, expected one from ${built.path}/sw/bin/ely-shell`,
        switched.shells.some((shell) => initial.shells.some((old) => old.pid === shell.pid)) && "the main shell was not restarted",
        !(await quickshells()).some((process) => process.pid === lockPid) && `the stand-in lock screen (pid ${lockPid}) was ended`,
        (await rounding()) !== rounder && `decoration:rounding is not ${rounder}`,
        oneLine(await guest("ely-shell ipc call background token radius.xl")) !== String(rounder) && `the main shell does not read radius.xl ${rounder}`,
      ].filter(Boolean);
      if (problems.length) throw new Error(`after the switch: ${problems.join("; ")}`);
      log(
        `config switch: ${Math.round(performance.now() - written)} ms from writing design/tokens.json to the VM running ${built.path}, Hyprland on ${switched.config} (decoration:rounding ${rounder}) and one main shell (pid ${switched.shells[0].pid}) from its ely-shell reading radius.xl ${rounder}; the stand-in lock screen (pid ${lockPid}) kept running`,
      );

      written = performance.now();
      writeFileSync(tokensFile, replaceOnce(tokensText, '"radius": {', '"radius": {,', tokensFile));
      const broken = await rebuild();
      if (broken.ok) throw new Error(`a rebuild with a syntax error in design/tokens.json built ${broken.path}`);
      const printed = reportRebuildFailure(broken.lines);
      if (!/error/.test(printed)) throw new Error(`the failed rebuild printed no error: ${printed}`);
      const kept = { ...(await desktopState()), rounding: await rounding() };
      if (kept.system !== switched.system || kept.loaded !== switched.config || !kept.runsSystem || kept.shells[0].pid !== switched.shells[0].pid || kept.rounding !== rounder) {
        throw new Error(`after the failed rebuild the guest is ${JSON.stringify(kept)}, expected it as after the switch: ${JSON.stringify(switched)}`);
      }
      log(`config switch with a syntax error: the rebuild failed ${Math.round(performance.now() - written)} ms after writing design/tokens.json, its error was printed (${broken.lines.length} lines), and the VM kept ${kept.system}, Hyprland on ${kept.loaded} (decoration:rounding ${kept.rounding}) and its main shell (pid ${kept.shells[0].pid})`);

      shuttingDown = true;
      agent.send("guest-shutdown");
      await pollUntil(() => code !== null, { timeoutMs: 120000, intervalMs: 100, what: "the VM to power off", signal });
      if (code !== 0) throw new Error(`the VM exited with ${code} after shutdown`);
      log("the VM powered off");
      log("selftest: ok");
      return 0;
    } finally {
      unwatch?.();
      await rebuilds?.close();
      agent?.close();
      for (const name of SIGNALS) process.off(name, interrupt);
    }
  }, steps.timeouts);
}
