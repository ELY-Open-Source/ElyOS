// Runs `nix <args>` in the caller's current directory: inside the `elyos` WSL distro on Windows, natively elsewhere.
import { spawnSync } from "node:child_process";
import { DEV_USER, DISTRO, toWslPath } from "./lib/paths.mjs";

const args = process.argv.slice(2);
const [cmd, argv] =
  process.platform === "win32"
    ? [
        "wsl.exe",
        [
          "-d", DISTRO, "-u", DEV_USER, "--cd", toWslPath(process.cwd()),
          "-e", "/run/current-system/sw/bin/bash", "-lc", 'exec nix "$@"', "nix", ...args,
        ],
      ]
    : ["nix", args];

const res = spawnSync(cmd, argv, { stdio: "inherit", env: { ...process.env, WSL_UTF8: "1" } });
if (res.error) throw res.error;
if (res.status === null) throw new Error(`${cmd} terminated by signal ${res.signal}`);
process.exit(res.status);
