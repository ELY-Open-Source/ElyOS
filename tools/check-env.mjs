// Prints where the dev environment stores its data and fails unless every location is on drive E:.
import { existsSync, readFileSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import { cacheDir, DEV_USER, DISTRO } from "./lib/paths.mjs";
import { findDistro, wslExec } from "./lib/wsl.mjs";
import { decodeWslPath, getIniValue } from "./lib/wslconfig.mjs";

const REQUIRED_DRIVE = "E:\\";

if (process.platform !== "win32") {
  throw new Error("check-env.mjs checks the Windows WSL environment and only runs on Windows");
}

function registeredDistro() {
  const distro = findDistro();
  if (!distro) throw new Error(`WSL distro ${DISTRO} is not registered; run node tools/setup-env.mjs`);
  return distro;
}

function swapFilePath() {
  const configPath = path.join(os.homedir(), ".wslconfig");
  const value = existsSync(configPath) ? getIniValue(readFileSync(configPath, "utf8"), "wsl2", "swapFile") : undefined;
  if (value === undefined) throw new Error(`${configPath} has no [wsl2] swapFile; WSL would use its default under %TEMP%`);
  const file = path.resolve(decodeWslPath(value));
  // Starting the distro boots the WSL VM, which creates the swap file if it is missing.
  wslExec(DEV_USER, ["true"]);
  if (!existsSync(file)) throw new Error(`swap file ${file} does not exist although WSL is running`);
  return file;
}

function nixStoreDisk(distro) {
  const [rootDev, storeDev, fsType] = wslExec(DEV_USER, ["sh", "-c", 'stat -c %d / /nix/store && stat -f -c %T /nix/store'], {
    capture: true,
  })
    .trim()
    .split(/\s+/);
  if (rootDev !== storeDev) throw new Error(`/nix/store is not on the distro root filesystem (dev ${storeDev} vs ${rootDev})`);
  if (fsType !== "ext2/ext3") throw new Error(`/nix/store filesystem is ${fsType}, expected the distro ext4 disk`);
  const vhd = path.join(distro.BasePath, distro.VhdFileName);
  if (!existsSync(vhd)) throw new Error(`distro disk ${vhd} does not exist`);
  return vhd;
}

const distro = registeredDistro();
const items = [
  ["distro BasePath", distro.BasePath],
  ["swap file", swapFilePath()],
  ["nix store disk", nixStoreDisk(distro)],
  ["script cache dir", cacheDir],
];

let failed = false;
for (const [name, location] of items) {
  const ok = location.toUpperCase().startsWith(REQUIRED_DRIVE);
  failed ||= !ok;
  console.log(`${ok ? "ok  " : "FAIL"} ${name}: ${location}`);
}
if (failed) {
  console.error(`some locations are not on ${REQUIRED_DRIVE}`);
  process.exit(1);
}
