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
