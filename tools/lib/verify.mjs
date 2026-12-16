export const STAGES = ["lint", "type", "build", "test", "run", "rule"];
const NOT_APPLICABLE = "不适用";
const MISSING = "资源缺失";
/** Stands in for a stage that has no checks at all, which ELY_VERIFY_NO_SKIP=1 also refuses. */
export const EMPTY_STAGE = { name: "(stage)", skip: "this stage has no checks yet", kind: NOT_APPLICABLE };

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
 * Returns {name, stage} for checks to run and {name, stage, skip, kind} for those that cannot run here:
 * kind 不适用 when the check does not exist for this system, 资源缺失 when this machine lacks a feature it needs.
 */
export function planChecks({ names, system, required, features }) {
  const all = [...new Set(Object.values(names).flat())].sort();
  return all.map((name) => {
    const stage = name.split("-")[0];
    if (!names[system]?.includes(name)) {
      const systems = Object.keys(names).filter((s) => names[s].includes(name)).sort();
      return { name, stage, skip: `not available for ${system}, only for ${systems.join(", ")}`, kind: NOT_APPLICABLE };
    }
    const missing = required[name].filter((f) => !features.includes(f));
    if (missing.length) {
      return { name, stage, skip: `needs system feature ${missing.join(", ")}, which this machine lacks`, kind: MISSING };
    }
    return { name, stage };
  });
}

/** The run stage's preview self-test: the preview VM is x86_64-linux and needs KVM. Returns {skip, kind} when it cannot run here. */
export function planPreviewRun({ system, features }) {
  if (system !== "x86_64-linux") return { skip: `the preview VM is x86_64-linux, this machine is ${system}`, kind: NOT_APPLICABLE };
  if (!features.includes("kvm")) return { skip: "the preview VM needs KVM, which this machine lacks", kind: MISSING };
  return {};
}

/** The build stage: one toplevel build per NixOS configuration; configs maps each name to its system. */
export function planBuilds({ configs, system }) {
  return Object.keys(configs).sort().map((name) => {
    const entry = { name: `build-${name}`, stage: "build", attr: `.#nixosConfigurations.${name}.config.system.build.toplevel` };
    if (configs[name] === system) return entry;
    return { ...entry, skip: `the configuration is ${configs[name]}, this machine is ${system}`, kind: NOT_APPLICABLE };
  });
}

/** The log line for a skipped entry, and the failure to report when ELY_VERIFY_NO_SKIP=1 forbids skipping (else null). */
export function skipReport({ name, skip, kind }, noSkip) {
  return { line: `  ${name}: SKIP(${kind}): ${skip}`, fail: noSkip ? `${name} (ELY_VERIFY_NO_SKIP=1 forbids skipping)` : null };
}

/** The entries shard "k/n" (ELY_VERIFY_SHARD) runs: every n-th entry from the k-th, so the n shards together run each entry once; without a shard, all. */
export function shardOf(entries, shard) {
  if (shard === undefined) return entries;
  const match = /^([1-9]\d*)\/([1-9]\d*)$/.exec(shard);
  const [k, n] = match ? [BigInt(match[1]), BigInt(match[2])] : [];
  if (!match || k > n) throw new Error(`ELY_VERIFY_SHARD must be k/n with 1 <= k <= n, got "${shard}"`);
  return entries.filter((_, i) => BigInt(i) % n === k - 1n);
}
