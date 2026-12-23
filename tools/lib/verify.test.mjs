import assert from "node:assert/strict";
import { test } from "node:test";
import * as V from "./verify.mjs";

const LINUX_VM = ["kvm", "nixos-test"];

test("on Linux without KVM a VM check is skipped as 资源缺失 for the missing feature, other checks still run", () => {
  const names = { "x86_64-linux": ["lint-format", "test-session"] };
  const required = { "lint-format": [], "test-session": LINUX_VM };
  const features = V.hostFeatures(["benchmark", "big-parallel", "kvm", "nixos-test"], false);
  assert.deepEqual(V.planChecks({ names, system: "x86_64-linux", required, features }), [
    { name: "lint-format", stage: "lint" },
    { name: "test-session", stage: "test", skip: "needs system feature kvm, which this machine lacks", kind: "资源缺失", systems: ["x86_64-linux"], missing: ["kvm"] },
  ]);
});

test("on Darwin a Linux-only check is listed as 不适用 for the system, not dropped", () => {
  const names = { "x86_64-linux": ["lint-format", "test-session"], "aarch64-darwin": ["lint-format"] };
  assert.deepEqual(V.planChecks({ names, system: "aarch64-darwin", required: { "lint-format": [] }, features: [] }), [
    { name: "lint-format", stage: "lint" },
    { name: "test-session", stage: "test", skip: "not available for aarch64-darwin, only for x86_64-linux", kind: "不适用", systems: ["x86_64-linux"] },
  ]);
});

test("with KVM present and configured the VM check runs", () => {
  const names = { "x86_64-linux": ["test-session"] };
  const features = V.hostFeatures(["kvm", "nixos-test"], true);
  assert.deepEqual(V.planChecks({ names, system: "x86_64-linux", required: { "test-session": LINUX_VM }, features }), [
    { name: "test-session", stage: "test" },
  ]);
});

test("every nix call that reads the flake refuses lock changes; --no-write-lock-file is absent because it re-allows in-memory updates", () => {
  assert.deepEqual(V.lockedFlakeArgs(["build", ".#x"]), ["build", ".#x", "--no-update-lock-file"]);
});

test("the preview self-test runs on x86_64-linux with KVM, is 资源缺失 without KVM and 不适用 on other systems", () => {
  assert.deepEqual(V.planPreviewRun({ system: "x86_64-linux", features: ["kvm", "nixos-test"] }), {});
  assert.deepEqual(V.planPreviewRun({ system: "x86_64-linux", features: ["nixos-test"] }), {
    skip: "the preview VM needs KVM, which this machine lacks",
    kind: "资源缺失",
    systems: ["x86_64-linux"],
    missing: ["kvm"],
  });
  assert.deepEqual(V.planPreviewRun({ system: "aarch64-darwin", features: [] }), {
    skip: "the preview VM is x86_64-linux, this machine is aarch64-darwin",
    kind: "不适用",
    systems: ["x86_64-linux"],
  });
});

test("the build stage builds every NixOS configuration of this system and lists the others as 不适用", () => {
  const configs = { board: "riscv64-linux", vm: "x86_64-linux", "vm-aarch64": "aarch64-linux" };
  const attr = (n) => `.#nixosConfigurations.${n}.config.system.build.toplevel`;
  assert.deepEqual(V.planBuilds({ configs, system: "x86_64-linux" }), [
    { name: "build-board", stage: "build", attr: attr("board"), skip: "the configuration is riscv64-linux, this machine is x86_64-linux", kind: "不适用", systems: ["riscv64-linux"] },
    { name: "build-vm", stage: "build", attr: attr("vm") },
    { name: "build-vm-aarch64", stage: "build", attr: attr("vm-aarch64"), skip: "the configuration is aarch64-linux, this machine is x86_64-linux", kind: "不适用", systems: ["aarch64-linux"] },
  ]);
});

test("the build stage builds every package of this system and lists the others as 不适用", () => {
  const packages = { "aarch64-linux": ["ely-sdk-python", "elyd"], "x86_64-linux": ["elyd"] };
  assert.deepEqual(V.planPackages({ packages, system: "aarch64-linux" }), [
    { name: "build-package-ely-sdk-python", stage: "build", attr: ".#packages.aarch64-linux.ely-sdk-python" },
    { name: "build-package-elyd", stage: "build", attr: ".#packages.aarch64-linux.elyd" },
  ]);
  assert.deepEqual(V.planPackages({ packages, system: "x86_64-linux" }), [
    { name: "build-package-ely-sdk-python", stage: "build", attr: ".#packages.x86_64-linux.ely-sdk-python", skip: "not available for x86_64-linux, only for aarch64-linux", kind: "不适用", systems: ["aarch64-linux"] },
    { name: "build-package-elyd", stage: "build", attr: ".#packages.x86_64-linux.elyd" },
  ]);
});

// A flake as CI sees it: test-bar needs KVM everywhere, the ARM job's own tests only on x86_64.
const OWN = ["test-elyd", "test-kernel", "test-session"];
const FLAKE = {
  names: { "x86_64-linux": ["lint-format", "test-bar", "test-office", ...OWN], "aarch64-linux": ["lint-format", "test-bar", ...OWN] },
  required: { "lint-format": [], "test-bar": LINUX_VM, "test-office": LINUX_VM, ...Object.fromEntries(OWN.map((n) => [n, ["nixos-test"]])) },
  configs: { vm: "x86_64-linux", "vm-aarch64": "aarch64-linux" },
  packages: { "x86_64-linux": ["ely-office", "elyd"], "aarch64-linux": ["elyd"] },
};
const without = (names, gone) => names.filter((n) => !gone.includes(n));

// The names a job of `system` fails for before it runs anything, with ELY_VERIFY_NO_SKIP=1.
function refused(system, features, change = {}, shard = undefined) {
  const flake = { ...FLAKE, ...change };
  const all = [
    ...V.planChecks({ ...flake, system, features }),
    ...V.planPackages({ ...flake, system }),
    ...V.planBuilds({ ...flake, system }),
    { name: "preview-selftest", stage: "run", ...V.planPreviewRun({ system, features }) },
  ];
  const skips = V.shardOf(all, shard).filter((e) => e.skip && V.skipReport(e, true, system).fail).map((e) => e.name);
  assert.ok(all.every((e) => !e.skip || V.skipReport(e, false, system).fail === null), "without ELY_VERIFY_NO_SKIP=1 no skip fails");
  return [...V.absentChecks(all, system), ...skips].sort();
}
const arm = (change, features = ["nixos-test"], shard = undefined) => refused("aarch64-linux", features, change, shard);
const x86 = (change, features = LINUX_VM) => refused("x86_64-linux", features, change);

test("both CI jobs may skip what the other one runs", () => {
  assert.deepEqual(arm(), []);
  assert.deepEqual(x86(), []);
});

test("the ARM job fails when one of its own tests is skipped or gone, here or everywhere", () => {
  const { names, required } = FLAKE;
  assert.deepEqual(arm({ names: { ...names, "aarch64-linux": without(names["aarch64-linux"], OWN) } }), OWN);
  assert.deepEqual(arm({ names: Object.fromEntries(Object.entries(names).map(([s, n]) => [s, without(n, OWN)])) }), OWN);
  assert.deepEqual(arm({ required: { ...required, "test-elyd": LINUX_VM } }), ["test-elyd"]);
});

test("the ARM job may lack KVM and no other feature", () => {
  assert.deepEqual(arm({}, []), ["test-bar", ...OWN]);
});

test("a check only ARM has fails both jobs when the ARM job cannot run it or does not name it", () => {
  const change = { names: { ...FLAKE.names, "aarch64-linux": [...FLAKE.names["aarch64-linux"], "test-arm"] }, required: { ...FLAKE.required, "test-arm": LINUX_VM } };
  assert.deepEqual(arm(change), ["test-arm"]);
  assert.deepEqual(x86(change), ["test-arm"]);
});

test("the ARM job fails without its NixOS configuration, and both jobs fail for one no job builds", () => {
  assert.deepEqual(arm({ configs: { vm: "x86_64-linux" } }), ["build-vm-aarch64"]);
  assert.deepEqual(arm({ configs: { "vm-aarch64": "x86_64-linux" } }), ["build-vm-aarch64"]);
  const change = { configs: { ...FLAKE.configs, board: "riscv64-linux" } };
  assert.deepEqual(arm(change), ["build-board"]);
  assert.deepEqual(x86(change), ["build-board"]);
});

test("the ARM job fails for a package only x86_64 has, but for ely-office", () => {
  assert.deepEqual(arm({ packages: { "x86_64-linux": ["ely-office", "ely-sdk-python", "elyd"], "aarch64-linux": ["elyd"] } }), ["build-package-ely-sdk-python"]);
  assert.deepEqual(arm({ packages: { "x86_64-linux": ["ely-office", "elyd"] } }), ["build-package-elyd"]);
});

test("the x86_64 job without KVM fails for every VM test that needs it, also those the ARM job runs", () => {
  const required = { ...FLAKE.required, ...Object.fromEntries(OWN.map((n) => [n, LINUX_VM])) };
  assert.deepEqual(x86({ required }, ["nixos-test"]), ["preview-selftest", "test-bar", ...OWN, "test-office"].sort());
});

test("a system without a CI job may skip nothing", () => {
  assert.deepEqual(refused("aarch64-darwin", [], { names: { ...FLAKE.names, "aarch64-darwin": ["lint-format"] } }), ["build-package-ely-office", "build-package-elyd", "build-vm", "build-vm-aarch64", "preview-selftest", "test-bar", ...OWN, "test-office"].sort());
});

test("a shard does not miss a check another shard has, and every shard reports one that is gone", () => {
  const gone = { names: { ...FLAKE.names, "x86_64-linux": without(FLAKE.names["x86_64-linux"], ["test-elyd"]), "aarch64-linux": without(FLAKE.names["aarch64-linux"], ["test-elyd"]) } };
  for (const shard of ["1/3", "2/3", "3/3"]) {
    assert.deepEqual(arm({}, ["nixos-test"], shard), []);
    assert.deepEqual(arm(gone, ["nixos-test"], shard), ["test-elyd"]);
  }
});

test("a CI job names the system it is for, and another or no name is an error", () => {
  assert.equal(V.systemMismatch("aarch64-linux", "aarch64-linux"), null);
  assert.match(V.systemMismatch("aarch64-linux", "x86_64-linux"), /aarch64-linux.*x86_64-linux/);
  assert.match(V.systemMismatch(undefined, "x86_64-linux"), /not set/);
});

test("a skip prints its kind and reason, and fails under ELY_VERIFY_NO_SKIP=1 unless another CI job runs it; a stage without checks counts as a skip", () => {
  const entry = { name: "test-session", stage: "test", skip: "needs system feature kvm, which this machine lacks", kind: "资源缺失", systems: ["x86_64-linux"], missing: ["kvm"] };
  assert.deepEqual(V.skipReport(entry, false, "x86_64-linux"), { line: "  test-session: SKIP(资源缺失): needs system feature kvm, which this machine lacks", fail: null });
  assert.equal(V.skipReport(entry, true, "x86_64-linux").fail, "test-session (ELY_VERIFY_NO_SKIP=1 forbids skipping)");
  assert.deepEqual(V.skipReport(V.EMPTY_STAGE, true, "x86_64-linux"), {
    line: "  (stage): SKIP(不适用): this stage has no checks yet",
    fail: "(stage) (ELY_VERIFY_NO_SKIP=1 forbids skipping)",
  });
});

test("for every n and list length, the n shards are disjoint and together hold each entry once; without a shard all run", () => {
  for (let length = 0; length <= 20; length++) {
    const entries = Array.from({ length }, (_, i) => ({ name: `check-${i}` }));
    assert.equal(V.shardOf(entries, undefined), entries);
    for (let n = 1; n <= 6; n++) {
      const shards = Array.from({ length: n }, (_, k) => V.shardOf(entries, `${k + 1}/${n}`));
      const union = shards.flat();
      assert.equal(union.length, length);
      assert.deepEqual(new Set(union), new Set(entries));
      for (const shard of shards) assert.ok(shard.length >= Math.floor(length / n) && shard.length <= Math.ceil(length / n));
    }
  }
});

test("a shard that is not k/n with 1 <= k <= n is an error, not an empty run", () => {
  for (const shard of ["", "0/3", "4/3", "1/0", "1", "a/b", "1/3/2", " 1/3", "9007199254740993/9007199254740992"]) {
    assert.throws(() => V.shardOf([{ name: "lint-format" }], shard), /ELY_VERIFY_SHARD must be k\/n/);
  }
});
