import { createHash } from "node:crypto";
import * as nodeFs from "node:fs";
import net from "node:net";
import path from "node:path";
import { cacheDir } from "./paths.mjs";

/** Returns why the configured swap file is not the swap WSL is using right now, or null when it is. */
export function swapProblem({ activeSwaps, fileExists, fileBusy, defaultBusy }) {
  if (activeSwaps !== 1) return `WSL has ${activeSwaps} active swap devices in /proc/swaps, expected exactly 1`;
  if (!fileExists) return "the configured swap file does not exist";
  if (!fileBusy) return "the configured swap file is not held open by the running WSL VM";
  if (defaultBusy.length) return `WSL still uses its default swap file: ${defaultBusy.join(", ")}`;
  return null;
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
