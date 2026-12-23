export const STAGES = ["lint", "type", "build", "test", "run", "rule"];
const NOT_APPLICABLE = "不适用";
const MISSING = "资源缺失";
/** The preview VM's system. */
const PREVIEW_SYSTEM = "x86_64-linux";
/**
 * The jobs of .github/workflows/verify.yml by system (TASKS.md D87); change both together. One with KVM runs all
 * its system has. One without runs `own` emulated or built, and every package but `noPackage`, which its system lacks.
 */
const CI_JOBS = {
  "x86_64-linux": { kvm: true, own: [] },
  "aarch64-linux": { kvm: false, own: ["build-vm-aarch64", "test-elyd", "test-kernel", "test-session"], noPackage: ["build-package-ely-office"] },
};
/** Stands in for a stage that has no checks at all, which ELY_VERIFY_NO_SKIP=1 also refuses. */
export const EMPTY_STAGE = { name: "(stage)", skip: "this stage has no checks yet", kind: NOT_APPLICABLE, systems: [] };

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
 * Returns {name, stage} for checks to run and {name, stage, skip, kind, systems} for those that cannot run here, with the systems that have it:
 * kind 不适用 when the check does not exist for this system, 资源缺失 when this machine lacks the features in missing.
 */
export function planChecks({ names, system, required, features }) {
  const all = [...new Set(Object.values(names).flat())].sort();
  return all.map((name) => {
    const systems = Object.keys(names).filter((s) => names[s].includes(name)).sort();
    const stage = name.split("-")[0];
    if (!systems.includes(system)) {
      return { name, stage, skip: `not available for ${system}, only for ${systems.join(", ")}`, kind: NOT_APPLICABLE, systems };
    }
    const missing = required[name].filter((f) => !features.includes(f));
    if (missing.length) {
      return { name, stage, skip: `needs system feature ${missing.join(", ")}, which this machine lacks`, kind: MISSING, systems, missing };
    }
    return { name, stage };
  });
}

/** The run stage's preview self-test: the preview VM is x86_64-linux and needs KVM. Returns {skip, kind, systems} when it cannot run here. */
export function planPreviewRun({ system, features }) {
  if (system !== PREVIEW_SYSTEM) return { skip: `the preview VM is x86_64-linux, this machine is ${system}`, kind: NOT_APPLICABLE, systems: [PREVIEW_SYSTEM] };
  if (!features.includes("kvm")) return { skip: "the preview VM needs KVM, which this machine lacks", kind: MISSING, systems: [PREVIEW_SYSTEM], missing: ["kvm"] };
  return {};
}

/** The build stage: one toplevel build per NixOS configuration; configs maps each name to its system. */
export function planBuilds({ configs, system }) {
  return Object.keys(configs).sort().map((name) => {
    const entry = { name: `build-${name}`, stage: "build", attr: `.#nixosConfigurations.${name}.config.system.build.toplevel` };
    if (configs[name] === system) return entry;
    return { ...entry, skip: `the configuration is ${configs[name]}, this machine is ${system}`, kind: NOT_APPLICABLE, systems: [configs[name]] };
  });
}

/** The build stage's first-party packages; packages maps each system to its package names. */
export function planPackages({ packages, system }) {
  return [...new Set(Object.values(packages).flat())].sort().map((name) => {
    const systems = Object.keys(packages).filter((s) => packages[s].includes(name)).sort();
    const entry = { name: `build-package-${name}`, stage: "build", attr: `.#packages.${system}.${name}` };
    if (systems.includes(system)) return entry;
    return { ...entry, skip: `not available for ${system}, only for ${systems.join(", ")}`, kind: NOT_APPLICABLE, systems };
  });
}

/** Whether the CI job of `system` may skip the entry: it is not one that job has to run, and by CI_JOBS another job runs it. */
function runsInOtherJob({ name, stage, systems, missing }, system) {
  const job = CI_JOBS[system];
  if (!job || job.own.includes(name)) return false;
  if (job.noPackage && name.startsWith("build-package-") && !job.noPackage.includes(name)) return false;
  if (missing && (job.kvm || missing.join() !== "kvm")) return false;
  return systems.some((other) => other !== system && CI_JOBS[other] && (CI_JOBS[other].kvm || stage === "build" || CI_JOBS[other].own.includes(name)));
}

/** The names the CI job of `system` has to run that are not in `all`, every shard's entries. */
export function absentChecks(all, system) {
  return (CI_JOBS[system]?.own ?? []).filter((name) => !all.some((entry) => entry.name === name));
}

/** What is wrong when a CI job is not on the system it names in ELY_VERIFY_SYSTEM, which the other jobs' skips rely on; else null. */
export function systemMismatch(expected, system) {
  if (expected === system) return null;
  return `ELY_VERIFY_NO_SKIP=1 needs ELY_VERIFY_SYSTEM, which is ${expected ?? "not set"}, to be this machine's ${system}`;
}

/** The log line for a skipped entry, and the failure to report when ELY_VERIFY_NO_SKIP=1 forbids skipping (else null): it allows only what another CI job runs. */
export function skipReport(entry, noSkip, system) {
  const { name, skip, kind } = entry;
  return { line: `  ${name}: SKIP(${kind}): ${skip}`, fail: noSkip && !runsInOtherJob(entry, system) ? `${name} (ELY_VERIFY_NO_SKIP=1 forbids skipping)` : null };
}

/** The entries shard "k/n" (ELY_VERIFY_SHARD) runs: every n-th entry from the k-th, so the n shards together run each entry once; without a shard, all. */
export function shardOf(entries, shard) {
  if (shard === undefined) return entries;
  const match = /^([1-9]\d*)\/([1-9]\d*)$/.exec(shard);
  const [k, n] = match ? [BigInt(match[1]), BigInt(match[2])] : [];
  if (!match || k > n) throw new Error(`ELY_VERIFY_SHARD must be k/n with 1 <= k <= n, got "${shard}"`);
  return entries.filter((_, i) => BigInt(i) % n === k - 1n);
}
