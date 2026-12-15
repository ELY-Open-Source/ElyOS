// Pure parts of tools/preview.mjs: arguments, where a VM's files go, guest commands and reading their output.
import path from "node:path";
import { KEPT_OUT } from "./kept-out.mjs";

/** Nix attribute paths built before a run: the VM's run script, and the Node that runs this tool inside WSL. */
export const VM_ATTR = ".#nixosConfigurations.preview.config.system.build.vm";
export const NODE_ATTR = ".#nixosConfigurations.preview.pkgs.nodejs";

/** The nine IPC targets of docs/design.md section 2.1. */
export const TARGETS = ["ai-panel", "background", "bar", "control-center", "launcher", "lock", "notifications", "osd", "session"];

const USAGE = "usage: node tools/preview.mjs [--selftest]";

/**
 * Parses the command line. The Windows side passes the copy of this tool inside WSL --vm <built VM> and
 * --changes-on-stdin: changed paths under the shared shell/ arrive as stdin lines, and the end of stdin means stop.
 */
export function parseArgs(argv) {
  const options = { selftest: false, vm: null, changesOnStdin: false };
  for (let i = 0; i < argv.length; i++) {
    if (argv[i] === "--selftest") options.selftest = true;
    else if (argv[i] === "--changes-on-stdin") options.changesOnStdin = true;
    else if (argv[i] === "--vm" && i + 1 < argv.length) options.vm = argv[++i];
    else throw new Error(`unknown argument ${argv[i]}\n${USAGE}`);
  }
  return options;
}

/**
 * Top-level entries of the worktree that a rebuild's snapshot leaves out, and whose changes rebuild nothing: KEPT_OUT,
 * which holds the VM's own files, and git's. Everything else, untracked files too, is what Nix may read.
 */
export const SNAPSHOT_EXCLUDED = [...KEPT_OUT, ".git"];
/** Attribute of the system a rebuild builds, in the snapshot. */
export const TOPLEVEL_ATTR = "nixosConfigurations.preview.config.system.build.toplevel";
/** The registration of that system's closure (hosts/vm/preview.nix), which the guest's Nix database loads before a switch. */
export const REGISTRATION_ATTR = "nixosConfigurations.preview.config.system.build.elyPreviewRegistration";

/**
 * What a change at rel, a / path relative to the worktree, means: under shell/ an edit for the guest's copy of it (rel
 * then relative to shell/); elsewhere one the system may be built from, as Nix reads any file of the worktree that it
 * is pointed at; under SNAPSHOT_EXCLUDED nothing. "." is an event that names no file, which may be either.
 */
export function changesOf(rel) {
  if (rel === ".") {
    return [
      { kind: "shell", rel: "." },
      { kind: "config", rel: "." },
    ];
  }
  const [top, ...rest] = rel.split("/");
  if (SNAPSHOT_EXCLUDED.includes(top)) return [];
  if (top === "shell") return [{ kind: "shell", rel: rest.length ? rest.join("/") : "." }];
  return [{ kind: "config", rel }];
}

/** One stdin line of --changes-on-stdin: kind is "shell" for a path under shell/, "config" for any other that changesOf keeps. */
export function changeLine(kind, rel) {
  return `${kind} ${rel}\n`;
}

/**
 * Writes changes as change lines to the stdin of the side in WSL until end(), which ends that stdin; changes after it
 * are dropped. A broken pipe means that side has exited, which its exit reports.
 */
export function forwardChanges(stdin) {
  let open = true;
  stdin.on("error", (error) => {
    if (error.code !== "EPIPE") throw error;
  });
  return {
    send(kind, rel) {
      if (open) stdin.write(changeLine(kind, rel));
    },
    end() {
      if (!open) return;
      open = false;
      stdin.end();
    },
  };
}

/** Parses a stdin line of --changes-on-stdin into {kind, rel}. */
export function parseChangeLine(line) {
  const space = line.indexOf(" ");
  const kind = line.slice(0, space);
  if (space < 0 || !["shell", "config"].includes(kind)) throw new Error(`not a change line: ${JSON.stringify(line)}`);
  return { kind, rel: line.slice(space + 1) };
}

/**
 * Keeps the end of a stream's output within maxBytes; lines() returns its last maxLines whole lines, so what is shown
 * of output of any size stays bounded.
 */
export class OutputTail {
  #maxBytes;
  #maxLines;
  // One byte more than shown: whether the byte before the shown part ends a line tells whether its first line is whole.
  #kept = Buffer.alloc(0);

  constructor(maxBytes, maxLines) {
    this.#maxBytes = maxBytes;
    this.#maxLines = maxLines;
  }

  push(chunk) {
    const all = Buffer.concat([this.#kept, Buffer.from(chunk)]);
    this.#kept = all.subarray(Math.max(0, all.length - this.#maxBytes - 1));
  }

  lines() {
    let shown = this.#kept;
    if (shown.length > this.#maxBytes) {
      const cutLineEnd = shown[0] === 0x0a ? 0 : shown.indexOf(0x0a);
      shown = cutLineEnd < 0 ? Buffer.alloc(0) : shown.subarray(cutLineEnd + 1);
    }
    const lines = shown.toString("utf8").split("\n");
    if (lines.at(-1) === "") lines.pop();
    return lines.slice(-this.#maxLines);
  }
}

/**
 * Runs build() on changed(), one build at a time: a change during a build outdates it, and another build follows. Only a
 * build that no change outdated reaches onResult. build() returns {result, cancel}; result resolves, never rejects, with
 * {ok: true, path, registration} or {ok: false, lines}, and cancel() resolves once the build has ended. close() takes no more changes,
 * cancels a running build and drops its result; it resolves once that build has ended.
 */
export class Rebuilds {
  #build;
  #onResult;
  #running = null;
  #outdated = false;
  #closed = null;

  constructor(build, onResult) {
    this.#build = build;
    this.#onResult = onResult;
  }

  changed() {
    if (this.#closed) return;
    if (this.#running) this.#outdated = true;
    else this.#start();
  }

  #start() {
    this.#outdated = false;
    const running = this.#build();
    this.#running = running;
    running.result.then((result) => {
      this.#running = null;
      if (this.#closed) return;
      if (this.#outdated) this.#start();
      else this.#onResult(result);
    });
  }

  close() {
    this.#closed ??= this.#running ? this.#running.cancel().then(() => {}) : Promise.resolve();
    return this.#closed;
  }
}

/**
 * Where one VM keeps its files: <worktree>/.vm/<mode>/, with mode "preview" or "selftest" so a self-test can run
 * while the preview of the same worktree is open; <worktree>/.vm/<mode>.lock lets one run of a mode at a time
 * clear and use that directory; <worktree>/.vm/<mode>.log, which outlives that directory, holds the output of the VM
 * and its supervisor; rebuild.stdout and rebuild.stderr in that directory hold the output of the last rebuild. Paths
 * are POSIX paths on the machine that runs QEMU.
 */
export function vmLayout(worktree, mode) {
  const dir = path.posix.join(worktree, ".vm", mode);
  const tmp = path.posix.join(dir, "tmp");
  const layout = {
    dir,
    disk: path.posix.join(dir, "disk.qcow2"),
    tmp,
    agentSocket: path.posix.join(tmp, "qga.sock"),
    log: path.posix.join(worktree, ".vm", `${mode}.log`),
    shellCopy: path.posix.join(dir, "shell"),
    flakeCopy: path.posix.join(dir, "flake"),
    rebuildStdout: path.posix.join(dir, "rebuild.stdout"),
    rebuildStderr: path.posix.join(dir, "rebuild.stderr"),
    lock: path.posix.join(worktree, ".vm", `${mode}.lock`),
  };
  return layout;
}

/**
 * Environment for the NixOS VM run script (nixos/modules/virtualisation/qemu-vm.nix and hosts/vm/preview.nix), which
 * runs with layout.tmp as its working directory. The script passes socket paths under $TMPDIR and under mktemp -d
 * (also $TMPDIR) to QEMU unquoted, and a unix socket path is limited to 107 bytes, so TMPDIR is "." rather than
 * layout.tmp, which may hold spaces or be long.
 */
export function vmEnv(layout, shellDir, headless) {
  return {
    NIX_DISK_IMAGE: layout.disk,
    TMPDIR: ".",
    USE_TMPDIR: "1",
    ELY_PREVIEW_SHELL: shellDir,
    QEMU_OPTS: headless ? "-display none" : "",
  };
}

/** Where hosts/vm/preview.nix mounts the shared shell/ in the guest, and the guest's copy that Quickshell loads. */
export const GUEST_SHARED = "/mnt/ely-shell";
export const GUEST_COPY = "/run/ely-preview/shell";
/** Taken by every copy into GUEST_COPY, the VM's boot-time copy too, so that two never write it at once. */
export const GUEST_COPY_LOCK = "/run/ely-preview.lock";

/**
 * The path under a watched directory's prefix that an fs.watch event names, with / separators; "." when the
 * event names no file; null when the path is outside the prefix.
 */
export function changedPath(name, prefix) {
  if (name === null || name === undefined) return ".";
  const rel = String(name).replaceAll("\\", "/");
  if (prefix === "") return rel;
  if (rel === prefix) return ".";
  return rel.startsWith(`${prefix}/`) ? rel.slice(prefix.length + 1) : null;
}

/** The directory to copy into the guest for a changed path: the path when it is a directory, else its nearest existing parent. */
export function syncDir(rel, isDir) {
  let dir = rel === "." || isDir(rel) ? rel : path.posix.dirname(rel);
  while (dir !== "." && !isDir(dir)) dir = path.posix.dirname(dir);
  return dir;
}

/** Guest shell command that copies the given directories of the shared shell/ into the guest's copy, deleting what is gone. */
export function guestSyncCommand(dirs) {
  const unique = dirs.includes(".") ? ["."] : [...new Set(dirs)];
  return unique
    .map((dir) => {
      const from = `${path.posix.join(GUEST_SHARED, dir)}/`;
      const to = `${path.posix.join(GUEST_COPY, dir)}/`;
      // --checksum: a same-length edit in the same second keeps size and mtime; --inplace: Quickshell can miss a reload of a renamed-over file.
      return `flock ${GUEST_COPY_LOCK} rsync --recursive --times --checksum --delete --mkpath --inplace ${shellQuote(from)} ${shellQuote(to)}`;
    })
    .join(" && ");
}

const GUEST_PATH = "/run/wrappers/bin:/run/current-system/sw/bin";

/** argv for the guest agent's guest-exec that runs a shell command as root with the system PATH. */
export function guestRoot(command) {
  return ["/run/current-system/sw/bin/bash", "-c", `export PATH=${GUEST_PATH}; ${command}`];
}

/** argv that runs a shell command as `user` in that user's Wayland session environment, with stderr in the output. */
export function guestUser(user, command) {
  const env = `export PATH=${GUEST_PATH} HOME=~${user} XDG_RUNTIME_DIR=/run/user/$(id -u ${user}) WAYLAND_DISPLAY=wayland-1 QS_CONFIG_PATH=/etc/ely/shell;`;
  // setpriv rather than runuser: no PAM session per command, which keeps each IPC probe short.
  return guestRoot(`setpriv --reuid=${user} --regid=$(id -g ${user}) --init-groups -- bash -c ${shellQuote(`${env} ${command}`)} 2>&1`);
}

export function shellQuote(text) {
  return `'${text.replaceAll("'", `'\\''`)}'`;
}

/** Config root of the main shell: hosts/vm/preview.nix and modules/nixos/ely-desktop/hyprland.nix put the shell there and set QS_CONFIG_PATH to it. */
export const MAIN_SHELL_ROOT = "/etc/ely/shell";

/**
 * Guest shell command, run as root, that lists the Quickshell processes of user: one line each of pid, executable, and
 * base64 of the NUL-separated command line and environment, tab-separated. A process that ends while it is read is left out.
 */
export function quickshellProcessesCommand(user) {
  return `uid=$(id -u ${user}) && for d in /proc/[0-9]*; do [ "$(stat -c %u "$d" 2>/dev/null)" = "$uid" ] || continue; exe=$(readlink "$d/exe" 2>/dev/null) || continue; case "\${exe##*/}" in .quickshell-wrapped|quickshell) ;; *) continue ;; esac; argv=$(base64 -w0 < "$d/cmdline" 2>/dev/null) || continue; env=$(base64 -w0 < "$d/environ" 2>/dev/null) || continue; printf '%s\\t%s\\t%s\\t%s\\n' "\${d#/proc/}" "$exe" "$argv" "$env"; done`;
}

/** The processes in the output of quickshellProcessesCommand, as {pid, argv, env}. */
export function parseProcesses(output) {
  const strings = (b64) => Buffer.from(b64, "base64").toString("utf8").split("\0").slice(0, -1);
  return output
    .split("\n")
    .filter(Boolean)
    .map((line) => {
      const fields = line.split("\t");
      if (fields.length !== 4 || !/^\d+$/.test(fields[0])) throw new Error(`not a process record: ${JSON.stringify(line)}`);
      const env = Object.fromEntries(strings(fields[3]).map((entry) => [entry.slice(0, entry.indexOf("=")), entry.slice(entry.indexOf("=") + 1)]));
      return { pid: Number(fields[0]), argv: strings(fields[2]), env };
    });
}

/** Quickshell options that take a value (quickshell --help of 0.3.2). */
const QUICKSHELL_VALUE_OPTIONS = ["-p", "--path", "-c", "--config", "-m", "--manifest", "--log-rules", "--debug"];

/** The config path a Quickshell process runs: --path, else QS_CONFIG_PATH; null for a named config (-c, -m) or a subcommand (ipc, log, …), which is no running shell. */
function configRoot({ argv, env }) {
  let root = env.QS_CONFIG_PATH ?? null;
  for (let i = 1; i < argv.length; i++) {
    const arg = argv[i];
    if (!arg.startsWith("-")) return null;
    const equals = arg.startsWith("--") ? arg.indexOf("=") : -1;
    const [name, inline] = equals > 0 ? [arg.slice(0, equals), arg.slice(equals + 1)] : /^-[pcm]./.test(arg) ? [arg.slice(0, 2), arg.slice(2)] : [arg, null];
    if (!QUICKSHELL_VALUE_OPTIONS.includes(name)) continue;
    const value = inline ?? argv[++i];
    if (name === "-p" || name === "--path") root = value ?? null;
    else if (["-c", "--config", "-m", "--manifest"].includes(name)) return null;
  }
  return root;
}

/** The main shells among Quickshell processes: those of the Hyprland instance with signature that run MAIN_SHELL_ROOT; a lock screen with its own root is not one. */
export function mainShells(processes, signature) {
  return processes.filter((process) => configRoot(process) === MAIN_SHELL_ROOT && process.env.HYPRLAND_INSTANCE_SIGNATURE === signature);
}

/** What the ely-shell script of modules/nixos/ely-desktop/hyprland.nix starts: its QML module, put first on the import path, and its Quickshell. */
export function elyShellLaunch(script) {
  const qmlImport = /^export QML_IMPORT_PATH=(\/nix\/store\/[^$\s]+)\$\{QML_IMPORT_PATH/m.exec(script)?.[1];
  const quickshell = /^exec (\/nix\/store\/\S+) "\$@"$/m.exec(script)?.[1];
  if (!qmlImport || !quickshell) throw new Error(`not the ely-shell script of hyprland.nix: ${JSON.stringify(script.slice(0, 400))}`);
  return { qmlImport, quickshell };
}

/** Whether a Quickshell process was started by launch: from its Quickshell, with its QML module first on the import path. */
export function runsLaunch(process, launch) {
  return process.argv[0] === launch.quickshell && (process.env.QML_IMPORT_PATH ?? "").split(":")[0] === launch.qmlImport;
}

/** The single line of a command's output, or null when the output is not exactly one newline-terminated line. */
export function oneLine(output) {
  return output.endsWith("\n") && output.indexOf("\n") === output.length - 1 ? output.slice(0, -1) : null;
}

/** Target names of `qs ipc show`, sorted; null when a line is not a target, function, property or signal line. */
export function ipcTargets(output) {
  const targets = [];
  for (const line of output.split("\n").filter(Boolean)) {
    const target = /^target (\S+)$/.exec(line);
    if (target) targets.push(target[1]);
    else if (!/^ {2}(function|property|signal) /.test(line)) return null;
  }
  return targets.sort();
}

/** Whether the greeter's state (`qs ipc call greeter state`) shows the card ready for a password; false for any other output. */
export function greeterReady(output) {
  const line = oneLine(output);
  if (line === null) return false;
  let state;
  try {
    state = JSON.parse(line);
  } catch {
    return false;
  }
  return state.ui === "submit" && state.settled === true && state.card?.focused === true;
}

/** Namespaces of all layers in `hyprctl -j layers` output. */
export function layerNamespaces(json) {
  const namespaces = [];
  for (const monitor of Object.values(JSON.parse(json))) {
    for (const level of Object.values(monitor.levels)) for (const layer of level) namespaces.push(layer.namespace);
  }
  return namespaces;
}

/** Returns text with the one occurrence of from replaced by to; throws unless from occurs exactly once. */
export function replaceOnce(text, from, to, file) {
  const count = text.split(from).length - 1;
  if (count !== 1) throw new Error(`expected exactly one ${JSON.stringify(from)} in ${file}, found ${count}`);
  return text.replace(from, to);
}

const outputs = { stdout: process.stdout, stderr: process.stderr };
const outputErrors = new Map();

/** Keeps the first error of this process's stdout and of its stderr for exitAfterOutput to report: one that breaks must neither end the process nor keep the other from saying why. */
export function keepOutputErrors() {
  for (const [name, stream] of Object.entries(outputs)) {
    stream.on("error", (error) => {
      if (!outputErrors.has(name)) outputErrors.set(name, error);
    });
  }
}

/**
 * Exits with code once stdout and stderr have taken everything written to them: process.exit alone drops what a slowly
 * read pipe has not taken yet. An error of either is reported on the other, and turns code 0 into 1.
 */
export async function exitAfterOutput(code) {
  for (const [name, stream] of Object.entries(outputs)) {
    // An empty write calls back once the stream has taken every write before it.
    const error = await new Promise((resolve) => stream.write("", resolve));
    if (error && !outputErrors.has(name)) outputErrors.set(name, error);
  }
  for (const [name, error] of outputErrors) {
    const other = name === "stdout" ? outputs.stderr : outputs.stdout;
    await new Promise((resolve) => other.write(`preview: writing to ${name} failed: ${error.message}\n`, resolve));
  }
  process.exit(outputErrors.size > 0 && code === 0 ? 1 : code);
}
