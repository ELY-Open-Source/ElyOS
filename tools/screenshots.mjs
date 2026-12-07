// Usage: node tools/screenshots.mjs <check>. Builds that check of the flake in the current directory and copies its PNG screenshots to docs/screenshots/.
import { execFileSync, spawnSync } from "node:child_process";
import { mkdirSync, writeFileSync } from "node:fs";
import path from "node:path";
import { nixCommand } from "./lib/nix.mjs";
import { lockedFlakeArgs } from "./lib/verify.mjs";

const args = process.argv.slice(2);
if (args.length !== 1) throw new Error("usage: node tools/screenshots.mjs <check>");
const check = args[0];

function nix(nixArgs, encoding = "utf8") {
  const [cmd, argv] = nixCommand(nixArgs);
  const res = spawnSync(cmd, argv, {
    stdio: ["inherit", "pipe", "inherit"],
    encoding,
    maxBuffer: 1 << 30,
    env: { ...process.env, WSL_UTF8: "1" },
  });
  if (res.error) throw res.error;
  if (res.status !== 0) throw new Error(`nix ${nixArgs.join(" ")} exited with ${res.status ?? res.signal}`);
  return res.stdout;
}

const system = JSON.parse(nix(["eval", "--impure", "--json", "--expr", "builtins.currentSystem"]));
const out = nix(lockedFlakeArgs(["build", "--no-link", "--print-out-paths", "-L", `.#checks.${system}.${check}`])).trim();
const entries = JSON.parse(nix(["store", "ls", "--json", out])).entries;
const pngs = Object.keys(entries).filter((name) => name.endsWith(".png"));
if (!pngs.length) throw new Error(`${out} contains no .png screenshot`);

const top = execFileSync("git", ["rev-parse", "--show-toplevel"], { encoding: "utf8" }).trim();
const dest = path.join(top, "docs", "screenshots");
mkdirSync(dest, { recursive: true });
for (const name of pngs.sort()) {
  const file = path.join(dest, name);
  writeFileSync(file, nix(["store", "cat", `${out}/${name}`], "buffer"));
  console.log(`${out}/${name} -> ${file}`);
}
