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
