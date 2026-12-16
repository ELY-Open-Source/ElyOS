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
    { name: "test-session", stage: "test", skip: "needs system feature kvm, which this machine lacks", kind: "资源缺失" },
  ]);
});

test("on Darwin a Linux-only check is listed as 不适用 for the system, not dropped", () => {
  const names = { "x86_64-linux": ["lint-format", "test-session"], "aarch64-darwin": ["lint-format"] };
  assert.deepEqual(V.planChecks({ names, system: "aarch64-darwin", required: { "lint-format": [] }, features: [] }), [
    { name: "lint-format", stage: "lint" },
    { name: "test-session", stage: "test", skip: "not available for aarch64-darwin, only for x86_64-linux", kind: "不适用" },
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
  });
  assert.deepEqual(V.planPreviewRun({ system: "aarch64-darwin", features: [] }), {
    skip: "the preview VM is x86_64-linux, this machine is aarch64-darwin",
    kind: "不适用",
  });
});

test("the build stage builds every NixOS configuration of this system and lists the others as 不适用", () => {
  const configs = { preview: "x86_64-linux", vm: "x86_64-linux" };
  const attr = (n) => `.#nixosConfigurations.${n}.config.system.build.toplevel`;
  assert.deepEqual(V.planBuilds({ configs, system: "x86_64-linux" }), [
    { name: "build-preview", stage: "build", attr: attr("preview") },
    { name: "build-vm", stage: "build", attr: attr("vm") },
  ]);
  assert.deepEqual(V.planBuilds({ configs, system: "aarch64-darwin" }), [
    { name: "build-preview", stage: "build", attr: attr("preview"), skip: "the configuration is x86_64-linux, this machine is aarch64-darwin", kind: "不适用" },
    { name: "build-vm", stage: "build", attr: attr("vm"), skip: "the configuration is x86_64-linux, this machine is aarch64-darwin", kind: "不适用" },
  ]);
});

test("a skip prints its kind and reason, and fails under ELY_VERIFY_NO_SKIP=1; a stage without checks counts as a skip", () => {
  const entry = { name: "test-session", skip: "needs system feature kvm, which this machine lacks", kind: "资源缺失" };
  assert.deepEqual(V.skipReport(entry, false), { line: "  test-session: SKIP(资源缺失): needs system feature kvm, which this machine lacks", fail: null });
  assert.equal(V.skipReport(entry, true).fail, "test-session (ELY_VERIFY_NO_SKIP=1 forbids skipping)");
  assert.deepEqual(V.skipReport(V.EMPTY_STAGE, true), {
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
