// Usage: node tools/preview.mjs [--selftest]. Starts this worktree's preview VM (nixosConfigurations.preview) in a window with its shell/ as Quickshell's config root and switches it to a rebuilt system on changes under modules/, hosts/, design/; --selftest boots it headless on copies of shell/ and the flake, times QML hot reloads and a system switch, and shuts down.
import { spawn, spawnSync } from "node:child_process";
import { mkdirSync, watch } from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { CONFIG_DIRS, changedPath, changeLine, exitAfterOutput, keepOutputErrors, NODE_ATTR, parseArgs, VM_ATTR } from "./lib/preview.mjs";

const worktree = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
keepOutputErrors();
const options = parseArgs(process.argv.slice(2));

// Imported only here: lib/paths.mjs asks git for the repository, which a Windows worktree's .git cannot answer inside WSL.
async function build(attr) {
  const { nixCommand } = await import("./lib/nix.mjs");
  const { lockedFlakeArgs } = await import("./lib/verify.mjs");
  const [cmd, argv] = nixCommand(lockedFlakeArgs(["build", "--no-link", "--print-out-paths", attr]), worktree);
  const res = spawnSync(cmd, argv, { stdio: ["inherit", "pipe", "inherit"], encoding: "utf8", env: { ...process.env, WSL_UTF8: "1" } });
  if (res.error) throw res.error;
  if (res.status !== 0) throw new Error(`nix build ${attr} exited with ${res.status ?? res.signal}`);
  return res.stdout.trim();
}

/** Runs the tool inside WSL; inotify there does not see changes to Windows drives, so this side watches shell/ and, for the preview, CONFIG_DIRS, and passes changes on stdin. */
async function runInWsl() {
  const { DEV_USER, DISTRO, toWslPath } = await import("./lib/paths.mjs");
  const vm = await build(VM_ATTR);
  const node = await build(NODE_ATTR);
  const argv = [
    "-d", DISTRO, "-u", DEV_USER, "--cd", toWslPath(worktree), "-e",
    "/run/current-system/sw/bin/env", "PATH=/run/wrappers/bin:/run/current-system/sw/bin",
    `${node}/bin/node`, "tools/preview.mjs", "--vm", vm, "--changes-on-stdin", ...(options.selftest ? ["--selftest"] : []),
  ];
  // The self-test recreates .vm/selftest/, so it is watched through .vm/, which stays.
  const [root, prefix] = options.selftest ? [path.join(worktree, ".vm"), "selftest/shell"] : [path.join(worktree, "shell"), ""];
  mkdirSync(root, { recursive: true });
  const child = spawn("wsl.exe", argv, { stdio: ["pipe", "inherit", "inherit"] });
  let running = true;
  const send = (kind, rel) => running && child.stdin.write(changeLine(kind, rel));
  const watchers = [
    watch(root, { recursive: true }, (_event, name) => {
      const rel = changedPath(name, prefix);
      if (rel !== null) send("shell", rel);
    }),
  ];
  // The self-test edits and rebuilds its own copy of the flake.
  if (!options.selftest) {
    for (const dir of CONFIG_DIRS) {
      watchers.push(watch(path.join(worktree, dir), { recursive: true }, (_event, name) => send("config", path.posix.join(dir, changedPath(name, "")))));
    }
  }
  // Ctrl+C ends stdin, on which the side in WSL stops the VM; this side waits for it.
  process.on("SIGINT", () => running && child.stdin.end());
  const code = await new Promise((resolve, reject) => {
    child.once("error", reject);
    child.once("exit", (status, signal) => resolve(status ?? `signal ${signal}`));
  });
  running = false;
  for (const watcher of watchers) watcher.close();
  return code === 0 ? 0 : 1;
}

if (process.platform === "win32") {
  await exitAfterOutput(await runInWsl());
} else if (process.platform === "linux") {
  const { preview, selftest } = await import("./lib/preview-run.mjs");
  const vm = options.vm ?? (await build(VM_ATTR));
  await exitAfterOutput(await (options.selftest ? selftest : preview)(vm, worktree, options.changesOnStdin));
} else {
  console.error(`preview: the VM is x86_64-linux and needs KVM; ${process.platform} cannot run it`);
  await exitAfterOutput(1);
}
