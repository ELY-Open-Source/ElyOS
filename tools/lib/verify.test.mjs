import assert from "node:assert/strict";
import { test } from "node:test";
import * as V from "./verify.mjs";

const LINUX_VM = ["kvm", "nixos-test"];

test("on Linux without KVM a VM check is skipped for the missing feature, other checks still run", () => {
  const names = { "x86_64-linux": ["lint-format", "test-session"] };
  const required = { "lint-format": [], "test-session": LINUX_VM };
  const features = V.hostFeatures(["benchmark", "big-parallel", "kvm", "nixos-test"], false);
  assert.deepEqual(V.planChecks({ names, system: "x86_64-linux", required, features }), [
    { name: "lint-format", stage: "lint" },
    { name: "test-session", stage: "test", skip: "needs system feature kvm, which this machine lacks" },
  ]);
});

test("on Darwin a Linux-only check is listed as skipped for the system, not dropped", () => {
  const names = { "x86_64-linux": ["lint-format", "test-session"], "aarch64-darwin": ["lint-format"] };
  assert.deepEqual(V.planChecks({ names, system: "aarch64-darwin", required: { "lint-format": [] }, features: [] }), [
    { name: "lint-format", stage: "lint" },
    { name: "test-session", stage: "test", skip: "not available for aarch64-darwin, only for x86_64-linux" },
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

test("the preview self-test runs on x86_64-linux with KVM and is skipped with a reason elsewhere", () => {
  assert.deepEqual(V.planPreviewRun({ system: "x86_64-linux", features: ["kvm", "nixos-test"] }), {});
  assert.deepEqual(V.planPreviewRun({ system: "x86_64-linux", features: ["nixos-test"] }), {
    skip: "the preview VM needs KVM, which this machine lacks",
  });
  assert.deepEqual(V.planPreviewRun({ system: "aarch64-darwin", features: [] }), {
    skip: "the preview VM is x86_64-linux, this machine is aarch64-darwin",
  });
});
