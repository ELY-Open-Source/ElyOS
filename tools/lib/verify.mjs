export const STAGES = ["lint", "type", "build", "test", "run", "rule"];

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
 * Decides per check whether it can run here. names maps every system to its check names; required maps
 * the checks of this system to their requiredSystemFeatures.
 * Returns {name, stage} for checks to run and {name, stage, skip} with the reason for those that cannot run here.
 */
export function planChecks({ names, system, required, features }) {
  const all = [...new Set(Object.values(names).flat())].sort();
  return all.map((name) => {
    const stage = name.split("-")[0];
    if (!names[system]?.includes(name)) {
      const systems = Object.keys(names).filter((s) => names[s].includes(name)).sort();
      return { name, stage, skip: `not available for ${system}, only for ${systems.join(", ")}` };
    }
    const missing = required[name].filter((f) => !features.includes(f));
    if (missing.length) {
      return { name, stage, skip: `needs system feature ${missing.join(", ")}, which this machine lacks` };
    }
    return { name, stage };
  });
}

/** The run stage's preview self-test: the preview VM is x86_64-linux and needs KVM. Returns {skip} with the reason when it cannot run here. */
export function planPreviewRun({ system, features }) {
  if (system !== "x86_64-linux") return { skip: `the preview VM is x86_64-linux, this machine is ${system}` };
  if (!features.includes("kvm")) return { skip: "the preview VM needs KVM, which this machine lacks" };
  return {};
}
