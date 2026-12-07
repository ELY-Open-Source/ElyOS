import assert from "node:assert/strict";
import { test } from "node:test";
import { gitOverlays } from "./nix.mjs";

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
