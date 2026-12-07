import * as nodeFs from "node:fs";
import path from "node:path";
import { DEV_USER, DISTRO, toWslPath } from "./paths.mjs";

/**
 * For a Windows git worktree containing cwd, the files whose WSL view must be replaced so that Nix
 * (libgit2) inside WSL can open it: the worktree's `.git` file and the back pointer `<gitdir>/gitdir`
 * both hold Windows paths. Returns [wslPath, content] pairs; empty when no rewrite is needed.
 */
export function gitOverlays(cwd, fs = nodeFs) {
  for (let dir = path.win32.resolve(cwd); ; dir = path.win32.dirname(dir)) {
    const dotGit = path.win32.join(dir, ".git");
    if (fs.existsSync(dotGit)) {
      if (fs.statSync(dotGit).isDirectory()) return [];
      const m = /^gitdir:\s*(.+?)\s*$/m.exec(fs.readFileSync(dotGit, "utf8"));
      if (!m) throw new Error(`${dotGit} has no gitdir line`);
      if (!/^[A-Za-z]:[\\/]/.test(m[1])) return [];
      const gitDir = toWslPath(m[1]);
      return [
        [toWslPath(dotGit), `gitdir: ${gitDir}`],
        [`${gitDir}/gitdir`, toWslPath(dotGit)],
      ];
    }
    if (path.win32.dirname(dir) === dir) return [];
  }
}

// Runs as root in a private mount namespace: bind-mounts each overlay, then drops to the dev user for nix.
const WSL_SCRIPT = `set -eu
export PATH=/run/wrappers/bin:/run/current-system/sw/bin
n=$1; shift
while [ "$n" -gt 0 ]; do
  f=$(mktemp); printf '%s\\n' "$2" > "$f"; chmod 644 "$f"; chown ${DEV_USER}:users "$f"
  mount --bind "$f" "$1"; rm "$f"; shift 2; n=$((n - 1))
done
exec runuser -u ${DEV_USER} -- /run/current-system/sw/bin/bash -lc 'exec nix "$@"' nix "$@"`;

/** Command and argv that run `nix <args>` in cwd: inside the `elyos` WSL distro on Windows, natively elsewhere. */
export function nixCommand(args, cwd = process.cwd()) {
  if (process.platform !== "win32") return ["nix", args];
  const overlays = gitOverlays(cwd);
  return [
    "wsl.exe",
    [
      "-d", DISTRO, "-u", "root", "--cd", toWslPath(cwd), "-e",
      "/run/current-system/sw/bin/unshare", "--mount", "--propagation", "private",
      "/run/current-system/sw/bin/bash", "-c", WSL_SCRIPT, "bash", String(overlays.length), ...overlays.flat(), ...args,
    ],
  ];
}
