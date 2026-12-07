import { execFileSync } from "node:child_process";

export const STAGES = ["lint", "type", "build", "test", "run", "rule"];

/** Directories that must never reach the Nix store; git must not track anything under them. */
export const KEPT_OUT = [".cindy-worktrees", ".env", ".vm", ".cache"];

/**
 * Appends the flag that makes nix fail instead of changing flake.lock, so a stale lock fails verify.
 * Not --no-write-lock-file: combined with it, nix 2.35 updates the lock in memory and goes on.
 */
export function lockedFlakeArgs(args) {
  return [...args, "--no-update-lock-file"];
}

/** System features this machine can build: nix's configured system-features, with kvm only if /dev/kvm exists. */
export function hostFeatures(configured, kvmDevice) {
  return configured.filter((f) => f !== "kvm" || kvmDevice);
}

/**
 * Decides per check whether it can run here. checks maps system -> check name -> requiredSystemFeatures.
 * Returns {name, stage} for checks to run and {name, stage, skip} with the reason for those that cannot run here.
 */
export function planChecks({ checks, system, features }) {
  const names = [...new Set(Object.values(checks).flatMap((c) => Object.keys(c)))].sort();
  return names.map((name) => {
    const stage = name.split("-")[0];
    const required = checks[system]?.[name];
    if (required === undefined) {
      const systems = Object.keys(checks).filter((s) => name in checks[s]).sort();
      return { name, stage, skip: `not available for ${system}, only for ${systems.join(", ")}` };
    }
    const missing = required.filter((f) => !features.includes(f));
    if (missing.length) {
      return { name, stage, skip: `needs system feature ${missing.join(", ")}, which this machine lacks` };
    }
    return { name, stage };
  });
}

/** Files git tracks under KEPT_OUT in the repository containing dir, as repo-relative paths. */
export function trackedForbidden(dir) {
  const git = (...args) => execFileSync("git", ["-C", dir, ...args], { encoding: "utf8" });
  const top = git("rev-parse", "--show-toplevel").trim();
  const out = execFileSync("git", ["-C", top, "ls-files", "-z", "--", ...KEPT_OUT], { encoding: "utf8" });
  return out.split("\0").filter(Boolean);
}
