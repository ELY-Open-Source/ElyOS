// Runs `nix <args>` in the caller's current directory: inside the `elyos` WSL distro on Windows, natively elsewhere.
import { spawnSync } from "node:child_process";
import { nixCommand } from "./lib/nix.mjs";

const [cmd, argv] = nixCommand(process.argv.slice(2));
const res = spawnSync(cmd, argv, { stdio: "inherit", env: { ...process.env, WSL_UTF8: "1" } });
if (res.error) throw res.error;
if (res.status === null) throw new Error(`${cmd} terminated by signal ${res.signal}`);
process.exit(res.status);
