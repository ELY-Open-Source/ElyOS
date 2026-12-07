import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { randomUUID } from "node:crypto";
import { mkdirSync, rmSync, writeFileSync } from "node:fs";
import path from "node:path";
import { test } from "node:test";
import { cacheDir } from "./paths.mjs";
import * as V from "./verify.mjs";

const LINUX_VM = ["kvm", "nixos-test"];

test("on Linux without KVM a VM check is skipped for the missing feature, other checks still run", () => {
  const checks = { "x86_64-linux": { "lint-format": [], "test-session": LINUX_VM } };
  const features = V.hostFeatures(["benchmark", "big-parallel", "kvm", "nixos-test"], false);
  assert.deepEqual(V.planChecks({ checks, system: "x86_64-linux", features }), [
    { name: "lint-format", stage: "lint" },
    { name: "test-session", stage: "test", skip: "needs system feature kvm, which this machine lacks" },
  ]);
});

test("on Darwin a Linux-only check is listed as skipped for the system, not dropped", () => {
  const checks = {
    "x86_64-linux": { "lint-format": [], "test-session": LINUX_VM },
    "aarch64-darwin": { "lint-format": [] },
  };
  assert.deepEqual(V.planChecks({ checks, system: "aarch64-darwin", features: ["nixos-test"] }), [
    { name: "lint-format", stage: "lint" },
    { name: "test-session", stage: "test", skip: "not available for aarch64-darwin, only for x86_64-linux" },
  ]);
});

test("with KVM present and configured the VM check runs", () => {
  const checks = { "x86_64-linux": { "test-session": LINUX_VM } };
  const features = V.hostFeatures(["kvm", "nixos-test"], true);
  assert.deepEqual(V.planChecks({ checks, system: "x86_64-linux", features }), [{ name: "test-session", stage: "test" }]);
});

test("files tracked by git under the directories kept out of the Nix store are listed", () => {
  const repo = path.join(cacheDir, `test-${randomUUID()}`);
  mkdirSync(path.join(repo, ".env"), { recursive: true });
  mkdirSync(path.join(repo, "src"), { recursive: true });
  try {
    const git = (...args) => execFileSync("git", ["-C", repo, ...args], { stdio: "pipe" });
    git("init", "-q");
    writeFileSync(path.join(repo, ".env", "disk.vhdx"), "x");
    writeFileSync(path.join(repo, "src", "ok.nix"), "{ }");
    assert.deepEqual(V.trackedForbidden(repo), []);
    git("add", "-f", ".env/disk.vhdx", "src/ok.nix");
    assert.deepEqual(V.trackedForbidden(repo), [".env/disk.vhdx"]);
    assert.deepEqual(V.trackedForbidden(path.join(repo, "src")), [".env/disk.vhdx"]);
  } finally {
    rmSync(repo, { recursive: true, force: true });
  }
});

test("every nix call that reads the flake refuses lock changes; --no-write-lock-file is absent because it re-allows in-memory updates", () => {
  assert.deepEqual(V.lockedFlakeArgs(["build", ".#x"]), ["build", ".#x", "--no-update-lock-file"]);
});
