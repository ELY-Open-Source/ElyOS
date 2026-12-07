import assert from "node:assert/strict";
import { execFileSync, spawnSync } from "node:child_process";
import { randomUUID } from "node:crypto";
import { mkdirSync, rmSync, writeFileSync } from "node:fs";
import path from "node:path";
import { test } from "node:test";
import * as N from "./nix.mjs";
import { gitOverlays } from "./nix.mjs";
import { cacheDir, toWslPath, worktreeRoot } from "./paths.mjs";

function withRepo(fn) {
  const repo = path.join(cacheDir, `test-${randomUUID()}`);
  mkdirSync(path.join(repo, ".env"), { recursive: true });
  mkdirSync(path.join(repo, "src"), { recursive: true });
  try {
    execFileSync("git", ["-C", repo, "init", "-q"]);
    writeFileSync(path.join(repo, ".env", "disk.vhdx"), "x");
    writeFileSync(path.join(repo, "src", "ok.nix"), "{ }");
    return fn(repo, (...args) => execFileSync("git", ["-C", repo, ...args], { stdio: "pipe" }));
  } finally {
    rmSync(repo, { recursive: true, force: true });
  }
}

test("files tracked by git under the directories kept out of the Nix store are listed", () => {
  withRepo((repo, git) => {
    assert.deepEqual(N.trackedKeptOut(repo), []);
    git("add", "-f", ".env/disk.vhdx", "src/ok.nix");
    assert.deepEqual(N.trackedKeptOut(repo), [".env/disk.vhdx"]);
    assert.deepEqual(N.trackedKeptOut(path.join(repo, "src")), [".env/disk.vhdx"]);
  });
});

test("every nix call from a repository that tracks files under a kept-out directory is refused", () => {
  withRepo((repo, git) => {
    assert.ok(N.nixCommand(["flake", "check"], repo));
    git("add", "-f", ".env/disk.vhdx");
    assert.throws(() => N.nixCommand(["flake", "check"], path.join(repo, "src")), /\.env\/disk\.vhdx/);
    assert.throws(() => N.nixCommand(["--version"], repo), /\.env\/disk\.vhdx/);
  });
});

test("a nix call outside any git repository is not blocked by the kept-out guard", () => {
  assert.ok(N.nixCommand(["--version"], path.parse(cacheDir).root));
});

test("check collection drops files that return null for a platform, keeps the rest", () => {
  const dir = path.join(cacheDir, `test-${randomUUID()}`);
  mkdirSync(path.join(dir, "lint"), { recursive: true });
  mkdirSync(path.join(dir, "test"), { recursive: true });
  const nixPath = (p) => (process.platform === "win32" ? toWslPath(p) : p);
  try {
    writeFileSync(path.join(dir, "lint", "fmt.nix"), '_: "fmt"\n');
    writeFileSync(path.join(dir, "lint", "notes.txt"), "not a check\n");
    writeFileSync(path.join(dir, "test", "only-linux.nix"), '{ pkgs, ... }: if pkgs.linux then "vm" else null\n');
    const collect = nixPath(path.join(worktreeRoot, "checks", "collect.nix"));
    // Paths go in as --argstr values: Nix path literals cannot hold spaces or non-ASCII characters.
    const expr = `{ collect, dir }: { result = builtins.mapAttrs (_: linux: builtins.attrNames (import (/. + collect) {
      dir = /. + dir; stages = [ "lint" "test" "rule" ]; args = { pkgs = { inherit linux; }; };
    })) { darwin = false; linux = true; }; }`;
    const pathArgs = ["--argstr", "collect", collect, "--argstr", "dir", nixPath(dir)];
    const [cmd, argv] = N.nixCommand(["eval", "--impure", "--json", ...pathArgs, "--expr", expr, "result"], dir);
    const res = spawnSync(cmd, argv, { encoding: "utf8", env: { ...process.env, WSL_UTF8: "1" } });
    assert.equal(res.status, 0, res.stderr);
    assert.deepEqual(JSON.parse(res.stdout), { darwin: ["lint-fmt"], linux: ["lint-fmt", "test-only-linux"] });
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

/** Minimal fs over a map of Windows paths: string = file content, null = directory. */
function fakeFs(entries) {
  const get = (p) => entries[p.replace(/[\\/]+$/, "")];
  return {
    existsSync: (p) => get(p) !== undefined,
    statSync: (p) => ({ isDirectory: () => get(p) === null }),
    readFileSync: (p) => get(p),
  };
}

test("a Windows git worktree gets its .git file and the back pointer rewritten to WSL paths", () => {
  const fs = fakeFs({ "E:\\repo\\.cindy-worktrees\\w\\.git": "gitdir: E:/repo/.git/worktrees/w\n" });
  assert.deepEqual(gitOverlays("E:\\repo\\.cindy-worktrees\\w\\tools\\lib", fs), [
    ["/mnt/e/repo/.cindy-worktrees/w/.git", "gitdir: /mnt/e/repo/.git/worktrees/w"],
    ["/mnt/e/repo/.git/worktrees/w/gitdir", "/mnt/e/repo/.cindy-worktrees/w/.git"],
  ]);
});

test("a main checkout, a relative gitdir and a directory outside git need no overlay", () => {
  assert.deepEqual(gitOverlays("E:\\repo\\tools", fakeFs({ "E:\\repo\\.git": null })), []);
  assert.deepEqual(gitOverlays("E:\\w", fakeFs({ "E:\\w\\.git": "gitdir: ../repo/.git/worktrees/w\n" })), []);
  assert.deepEqual(gitOverlays("E:\\plain\\dir", fakeFs({})), []);
});

test("a .git file without a gitdir line is reported, not ignored", () => {
  assert.throws(() => gitOverlays("E:\\w", fakeFs({ "E:\\w\\.git": "garbage\n" })), /no gitdir line/);
});
