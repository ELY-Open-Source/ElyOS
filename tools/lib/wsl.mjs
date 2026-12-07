import { run } from "./run.mjs";
import { DISTRO } from "./paths.mjs";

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

export function wslTerminate() {
  run("wsl.exe", ["--terminate", DISTRO]);
}
