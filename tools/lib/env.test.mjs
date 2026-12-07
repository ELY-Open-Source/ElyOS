import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";
import * as fs from "node:fs";
import { mkdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import path from "node:path";
import { test } from "node:test";
import { applyConfiguration, ensureSwapActive, swapProblem, withLock, writeFileAtomic } from "./env.mjs";
import { cacheDir } from "./paths.mjs";

const TARGET = "/etc/nixos/configuration.nix";

function fakeDistro(files, { rebuildFails }) {
  return (user, argv, opts = {}) => {
    assert.equal(user, "root");
    const [cmd, ...rest] = argv;
    if (cmd === "cat") {
      if (!(rest[0] in files)) throw new Error(`cat: ${rest[0]}: No such file`);
      return files[rest[0]];
    }
    if (cmd === "sh" && rest[1] === 'cat > "$1"') {
      files[rest[3]] = opts.input;
      return "";
    }
    if (cmd === "mv") {
      files[rest[1]] = files[rest[0]];
      delete files[rest[0]];
      return "";
    }
    if (cmd === "rm") {
      delete files[rest.at(-1)];
      return "";
    }
    if (cmd === "bash" && rest[1].includes("nixos-rebuild")) {
      if (rebuildFails) throw new Error("nixos-rebuild boot failed");
      return "";
    }
    throw new Error(`unexpected command ${argv.join(" ")}`);
  };
}

test("failed rebuild leaves the existing configuration.nix untouched", () => {
  const original = '{ ... }: { networking.hostName = "mine"; }\n';
  const files = { [TARGET]: original };
  assert.throws(() => applyConfiguration(fakeDistro(files, { rebuildFails: true }), TARGET, "{ new }\n"));
  assert.deepEqual(files, { [TARGET]: original });
});

test("successful rebuild installs the new configuration.nix", () => {
  const files = { [TARGET]: "{ old }\n" };
  applyConfiguration(fakeDistro(files, { rebuildFails: false }), TARGET, "{ new }\n");
  assert.deepEqual(files, { [TARGET]: "{ new }\n" });
});

test("a failed write keeps the previous .wslconfig intact", () => {
  const dir = path.join(cacheDir, `test-${randomUUID()}`);
  mkdirSync(dir, { recursive: true });
  try {
    const file = path.join(dir, ".wslconfig");
    writeFileSync(file, "[wsl2]\nmemory=8GB\n");
    const failingFs = {
      ...fs,
      writeFileSync(f, data) {
        fs.writeFileSync(f, String(data).slice(0, 3));
        throw new Error("disk full");
      },
    };
    assert.throws(() => writeFileAtomic(file, "[wsl2]\nmemory=8GB\nswapFile=x\n", failingFs));
    assert.equal(readFileSync(file, "utf8"), "[wsl2]\nmemory=8GB\n");
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test("swap is not reported as active when WSL has swap disabled or does not hold the file", () => {
  assert.notEqual(swapProblem({ fileExists: true, activeSwaps: 0, fileBusy: true }), null);
  assert.notEqual(swapProblem({ fileExists: true, activeSwaps: 1, fileBusy: false }), null);
  assert.equal(swapProblem({ fileExists: true, activeSwaps: 1, fileBusy: true }), null);
});

test("never shuts WSL down while other distros are running", () => {
  let shutdowns = 0;
  const deps = { inUse: () => false, running: () => ["Ubuntu"], shutdown: () => shutdowns++ };
  assert.throws(() => ensureSwapActive(deps), /Ubuntu/);
  assert.equal(shutdowns, 0);
});

test("shuts WSL down when nothing runs and swap is not yet active, skips when already active", () => {
  let shutdowns = 0;
  ensureSwapActive({ inUse: () => false, running: () => [], shutdown: () => shutdowns++ });
  assert.equal(shutdowns, 1);
  ensureSwapActive({ inUse: () => true, running: () => ["Ubuntu"], shutdown: () => shutdowns++ });
  assert.equal(shutdowns, 1);
});

test("a second concurrent setup is refused instead of importing twice", async () => {
  const name = `elyos-test-${randomUUID()}`;
  let release;
  const first = withLock(name, () => new Promise((r) => (release = r)));
  await assert.rejects(withLock(name, async () => "second"), /already running/);
  release();
  await first;
  assert.equal(await withLock(name, async () => "third"), "third");
});
