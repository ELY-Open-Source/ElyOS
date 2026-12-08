/**
 * Creates or updates the shared `elyos` WSL2 distro (NixOS-WSL) for development.
 *
 * The `elyos` distro is owned by this script: it may be removed at any time with
 * `wsl --unregister elyos` and rebuilt by re-running this script. Editing its system configuration by
 * hand is not supported: every run overwrites /etc/nixos/configuration.nix with the fixed content below
 * and runs `nixos-rebuild boot`, so any run converges to the same state. A failed rebuild exits with an
 * error and leaves the running generation unchanged; fix the cause and re-run. This script never runs
 * `wsl --shutdown`.
 *
 * `--wsl-memory <size>` (e.g. 7GB) also sets [wsl2] memory= in .wslconfig; without it that line is left as it is.
 */
import { createHash } from "node:crypto";
import * as fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { downloadVerified } from "./lib/download.mjs";
import { withLock } from "./lib/env.mjs";
import { cacheDir, DEV_USER, DISTRO, distroDir, envDir, mainRepoRoot, swapFile } from "./lib/paths.mjs";
import { log, run } from "./lib/run.mjs";
import { parseSetupArgs, setupEnv } from "./lib/setup.mjs";
import { lxssDistros, swapState } from "./lib/wsl.mjs";

const NIXOS_WSL_RELEASE = "2611.7.3";
const IMAGE_URL = `https://github.com/nix-community/NixOS-WSL/releases/download/${NIXOS_WSL_RELEASE}/nixos.wsl`;

if (process.platform !== "win32") {
  throw new Error("setup-env.mjs provisions the WSL distro and only runs on Windows; on Linux/macOS install Nix with flakes enabled directly");
}

const { wslMemory } = parseSetupArgs(process.argv.slice(2));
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
    wslMemory,
    stateVersion: "26.11",
  }),
);
