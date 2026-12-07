import { execFileSync } from "node:child_process";
import path from "node:path";
import { fileURLToPath } from "node:url";

export const DISTRO = "elyos";
export const DEV_USER = "dev";

export const worktreeRoot = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..", "..");

/** Main repository root: parent of the shared git dir, so all worktrees share one environment. */
export const mainRepoRoot = path.dirname(
  path.resolve(
    worktreeRoot,
    execFileSync("git", ["rev-parse", "--git-common-dir"], { cwd: worktreeRoot, encoding: "utf8" }).trim(),
  ),
);

export const envDir = path.join(mainRepoRoot, ".env");
export const distroDir = path.join(envDir, "wsl");
export const swapFile = path.join(envDir, "swap.vhdx");
export const cacheDir = path.join(worktreeRoot, ".cache");

/** Converts an absolute Windows path (E:\a\b) to its WSL automount path (/mnt/e/a/b). */
export function toWslPath(winPath) {
  const abs = path.win32.resolve(winPath);
  const m = /^([A-Za-z]):\\?(.*)$/.exec(abs);
  if (!m) throw new Error(`not a drive-letter path, cannot map into WSL: ${abs}`);
  const rest = m[2].split("\\").filter(Boolean).join("/");
  return `/mnt/${m[1].toLowerCase()}${rest ? `/${rest}` : ""}`;
}
