// Pure parts of tools/preview.mjs: arguments, where a VM's files go, guest commands and reading their output.
import path from "node:path";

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

/** Directories of the worktree whose changes rebuild the VM's system and switch the running VM to it. */
export const CONFIG_DIRS = ["modules", "hosts", "design"];
/** What the preview's system is built from: copied into the VM's flake copy before each rebuild. */
export const FLAKE_SOURCES = ["flake.nix", "flake.lock", "modules", "hosts", "design", "shell"];
/** Attribute of the system a rebuild builds, in the flake copy. */
export const TOPLEVEL_ATTR = "nixosConfigurations.preview.config.system.build.toplevel";

/** One stdin line of --changes-on-stdin: kind is "shell" for a path under shell/, "config" for one under CONFIG_DIRS. */
export function changeLine(kind, rel) {
  return `${kind} ${rel}\n`;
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
 * {ok: true, path} or {ok: false, lines}. close() cancels a running build and drops its result.
 */
export class Rebuilds {
  #build;
  #onResult;
  #running = null;
  #outdated = false;
  #closed = false;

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
    this.#closed = true;
    this.#running?.cancel();
  }
}

/**
 * Where one VM keeps its files: <worktree>/.vm/<mode>/, with mode "preview" or "selftest" so a self-test can run
 * while the preview of the same worktree is open; <worktree>/.vm/<mode>.lock lets one run of a mode at a time
 * clear and use that directory; <worktree>/.vm/<mode>.log, which outlives that directory, holds the output of the VM
 * and its supervisor. Paths are POSIX paths on the machine that runs QEMU.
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
