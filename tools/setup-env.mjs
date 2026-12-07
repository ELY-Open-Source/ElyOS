// Creates or updates the shared `elyos` WSL2 distro (NixOS-WSL) for development. Safe to re-run; never restarts WSL.
import { createHash } from "node:crypto";
import * as fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { downloadVerified } from "./lib/download.mjs";
import { withLock } from "./lib/env.mjs";
import { cacheDir, DEV_USER, DISTRO, distroDir, envDir, mainRepoRoot, swapFile } from "./lib/paths.mjs";
import { log, run } from "./lib/run.mjs";
import { setupEnv } from "./lib/setup.mjs";
import { lxssDistros, swapState } from "./lib/wsl.mjs";

const NIXOS_WSL_RELEASE = "2611.7.3";
const IMAGE_URL = `https://github.com/nix-community/NixOS-WSL/releases/download/${NIXOS_WSL_RELEASE}/nixos.wsl`;

if (process.platform !== "win32") {
  throw new Error("setup-env.mjs provisions the WSL distro and only runs on Windows; on Linux/macOS install Nix with flakes enabled directly");
}

fs.mkdirSync(envDir, { recursive: true });
const lockName = `elyos-setup-${createHash("sha256").update(mainRepoRoot.toLowerCase()).digest("hex").slice(0, 16)}`;
await withLock(lockName, () =>
  setupEnv({
    wsl: (argv, opts) => run("wsl.exe", argv, opts),
    distros: lxssDistros,
    download: () => downloadVerified(IMAGE_URL, cacheDir),
    swapState: (exec) => swapState(swapFile, exec),
    log,
    wslConfig: { file: path.join(os.homedir(), ".wslconfig"), backup: path.join(envDir, "wslconfig.bak"), fs },
    name: DISTRO,
    user: DEV_USER,
    distroDir,
    swapFile,
    stateVersion: "26.11",
  }),
);
