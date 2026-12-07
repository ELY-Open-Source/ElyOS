import { existsSync, readFileSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import { isFileBusy, swapProblem } from "./env.mjs";
import { DISTRO } from "./paths.mjs";
import { run } from "./run.mjs";
import { decodeWslPath, getIniValue } from "./wslconfig.mjs";

const LXSS = "HKCU\\Software\\Microsoft\\Windows\\CurrentVersion\\Lxss";

/** Reads the registry entries of every registered WSL distro. */
export function lxssDistros() {
  const out = run("reg", ["query", LXSS, "/s"], { capture: true });
  const distros = [];
  let cur = null;
  for (const line of out.split(/\r?\n/)) {
    if (/^HKEY_/.test(line)) {
      cur = /\\\{[0-9a-f-]+\}$/i.test(line) ? { key: line } : null;
      if (cur) distros.push(cur);
      continue;
    }
    const m = /^\s+(\S+)\s+REG_\w+\s+(.*)$/.exec(line);
    if (cur && m) cur[m[1]] = m[2];
  }
  return distros;
}

export function findDistro(name = DISTRO) {
  return lxssDistros().find((d) => d.DistributionName === name);
}

/**
 * Runs argv inside the distro (no shell, NixOS system PATH) as user, or as the default user when user is null.
 * Returns stdout when capture is set.
 */
export function wslExec(user, argv, opts = {}) {
  const env = ["/run/current-system/sw/bin/env", "PATH=/run/wrappers/bin:/run/current-system/sw/bin"];
  const as = user === null ? [] : ["-u", user];
  return run("wsl.exe", ["-d", DISTRO, ...as, "-e", ...env, ...argv], opts);
}

/** Names of the WSL distros that are currently running. */
export function runningDistros() {
  const rows = run("wsl.exe", ["--list", "--verbose"], { capture: true }).split(/\r?\n/).slice(1);
  return rows
    .map((r) => r.replace(/^\s*\*?\s*/, "").split(/\s+/))
    .filter(([name, state]) => name && state === "Running")
    .map(([name]) => name);
}

/** Number of swap devices active in the WSL VM (starts the distro, and with it the VM, if needed). */
export function activeSwapCount(user) {
  return wslExec(user, ["cat", "/proc/swaps"], { capture: true }).trim().split("\n").length - 1;
}

/** Path of [wsl2] swapFile in %USERPROFILE%\.wslconfig, or undefined when unset. */
export function configuredSwapFile() {
  const configPath = path.join(os.homedir(), ".wslconfig");
  if (!existsSync(configPath)) return undefined;
  const value = getIniValue(readFileSync(configPath, "utf8"), "wsl2", "swapFile");
  return value === undefined ? undefined : path.resolve(decodeWslPath(value));
}

/** Throws unless the running WSL VM swaps to file. Starts the distro as user to make sure the VM is up. */
export function assertSwapInUse(file, user) {
  const activeSwaps = activeSwapCount(user);
  const problem = swapProblem({ fileExists: existsSync(file), activeSwaps, fileBusy: isFileBusy(file) });
  if (problem) throw new Error(`swap file ${file}: ${problem}`);
}

export function wslTerminate() {
  run("wsl.exe", ["--terminate", DISTRO]);
}
