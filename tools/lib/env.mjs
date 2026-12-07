import { createHash } from "node:crypto";
import * as nodeFs from "node:fs";
import net from "node:net";
import path from "node:path";
import { cacheDir } from "./paths.mjs";

/** Replaces file via a sibling temp file and rename, so a failed write never leaves it truncated. */
export function writeFileAtomic(file, text, fs = nodeFs) {
  const temp = `${file}.${process.pid}.tmp`;
  try {
    fs.writeFileSync(temp, text);
    fs.renameSync(temp, file);
  } finally {
    fs.rmSync(temp, { force: true });
  }
}

/**
 * Builds the NixOS config from a staged copy and installs it as target only after nixos-rebuild succeeds.
 * exec(user, argv, opts) runs argv inside the distro.
 */
export function applyConfiguration(exec, target, config) {
  if (exec("root", ["cat", target], { capture: true }) === config) {
    exec("root", ["bash", "-lc", "nixos-rebuild boot"]);
    return;
  }
  const staged = `${target}.elyos-staged`;
  exec("root", ["sh", "-c", 'cat > "$1"', "sh", staged], { input: config });
  try {
    exec("root", ["bash", "-lc", 'nixos-rebuild boot -I nixos-config="$1"', "bash", staged]);
  } catch (err) {
    exec("root", ["rm", "-f", staged]);
    throw err;
  }
  exec("root", ["mv", staged, target]);
}

/** Returns why the configured swap file is not the swap WSL is using right now, or null when it is. */
export function swapProblem({ fileExists, activeSwaps, fileBusy }) {
  if (activeSwaps === 0) return "WSL is running without any swap (check [wsl2] swap in .wslconfig)";
  if (!fileExists) return "the configured swap file does not exist";
  if (!fileBusy) return "the configured swap file is not held open by the running WSL VM; WSL still uses an older swap setting";
  return null;
}

/**
 * Makes WSL pick up the configured swap file. Shuts WSL down only when no distro is running;
 * otherwise fails and names the distros the user has to stop.
 */
export function ensureSwapActive({ inUse, running, shutdown }) {
  if (inUse()) return false;
  const busy = running();
  if (busy.length) {
    throw new Error(
      `the new swapFile needs a WSL restart, but these distros are running: ${busy.join(", ")}. ` +
        "Stop them (wsl --terminate <name>), then re-run node tools/setup-env.mjs",
    );
  }
  shutdown();
  return true;
}

/** True when another process (the WSL VM) holds file open for writing. */
export function isFileBusy(file, fs = nodeFs) {
  let fd;
  try {
    fd = fs.openSync(file, "r+");
  } catch (err) {
    if (err.code === "EBUSY") return true;
    if (err.code === "ENOENT") return false;
    throw err;
  }
  fs.closeSync(fd);
  return false;
}

/** Runs fn while holding a machine-wide named-pipe lock; the OS releases it if this process dies. */
export async function withLock(name, fn) {
  const pipe =
    process.platform === "win32"
      ? `\\\\.\\pipe\\${name}`
      : path.join(cacheDir, `${createHash("sha256").update(name).digest("hex").slice(0, 16)}.sock`);
  if (process.platform !== "win32") nodeFs.mkdirSync(cacheDir, { recursive: true });
  const server = net.createServer();
  await new Promise((resolve, reject) => {
    server.once("error", (err) =>
      reject(err.code === "EADDRINUSE" ? new Error(`${name}: another setup is already running`) : err),
    );
    server.listen(pipe, resolve);
  });
  try {
    return await fn();
  } finally {
    await new Promise((resolve) => server.close(resolve));
  }
}
