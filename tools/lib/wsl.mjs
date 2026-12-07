import { existsSync, readdirSync, readFileSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import { isFileBusy } from "./env.mjs";
import { DISTRO } from "./paths.mjs";
import { run } from "./run.mjs";
import { decodeWslPath, getIniValue } from "./wslconfig.mjs";

const CURRENT_VERSION = "HKCU\\Software\\Microsoft\\Windows\\CurrentVersion";
const LXSS = `${CURRENT_VERSION}\\Lxss`;

/** Parses `reg query <Lxss> /s` output into one object per distro subkey. */
export function parseLxss(out) {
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

/** Registry entries of every registered WSL distro; empty when WSL has never registered one. */
export function lxssDistros(runCmd = run) {
  const subkeys = runCmd("reg", ["query", CURRENT_VERSION], { capture: true }).split(/\r?\n/);
  if (!subkeys.some((l) => l.trim().toLowerCase() === LXSS.replace(/^HKCU/, "HKEY_CURRENT_USER").toLowerCase())) return [];
  return parseLxss(runCmd("reg", ["query", LXSS, "/s"], { capture: true }));
}

export function findDistro(name = DISTRO) {
  return lxssDistros().find((d) => d.DistributionName === name);
}

/** Runs argv in the distro (no shell, NixOS system PATH) as user, or the default user when user is null. */
export function wslExec(user, argv, opts = {}) {
  const env = ["/run/current-system/sw/bin/env", "PATH=/run/wrappers/bin:/run/current-system/sw/bin"];
  return run("wsl.exe", ["-d", DISTRO, ...(user === null ? [] : ["-u", user]), "-e", ...env, ...argv], opts);
}

/** Path of [wsl2] swapFile in %USERPROFILE%\.wslconfig, or undefined when unset. */
export function configuredSwapFile() {
  const configPath = path.join(os.homedir(), ".wslconfig");
  if (!existsSync(configPath)) return undefined;
  const value = getIniValue(readFileSync(configPath, "utf8"), "wsl2", "swapFile");
  return value === undefined ? undefined : path.resolve(decodeWslPath(value));
}

/** WSL's default swap files: %TEMP%\swap.vhdx and %TEMP%\<subdir>\swap.vhdx, other than the configured one. */
export function defaultSwapFiles(configured) {
  const tmp = os.tmpdir();
  const dirs = readdirSync(tmp, { withFileTypes: true }).filter((e) => e.isDirectory());
  const same = (f) => path.resolve(f).toLowerCase() === path.resolve(configured).toLowerCase();
  return [path.join(tmp, "swap.vhdx"), ...dirs.map((e) => path.join(tmp, e.name, "swap.vhdx"))].filter(
    (f) => existsSync(f) && !same(f),
  );
}

/** Inputs for swapProblem. exec runs a command in the distro, which also starts the WSL VM. */
export function swapState(file, exec) {
  const swaps = exec("root", ["cat", "/proc/swaps"], { capture: true }).trim().split("\n");
  return {
    activeSwaps: swaps.length - 1,
    fileExists: existsSync(file),
    fileBusy: isFileBusy(file),
    defaultBusy: defaultSwapFiles(file).filter((f) => isFileBusy(f)),
  };
}
