// Prints where the dev environment stores its data and fails unless every location is on drive E:.
import { existsSync } from "node:fs";
import path from "node:path";
import { cacheDir, DEV_USER, DISTRO } from "./lib/paths.mjs";
import { assertSwapInUse } from "./lib/setup.mjs";
import { configuredSwapFile, findDistro, swapState, wslExec } from "./lib/wsl.mjs";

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
  const file = configuredSwapFile();
  if (file === undefined) throw new Error(".wslconfig has no [wsl2] swapFile; WSL would use its default under %TEMP%");
  assertSwapInUse(file, swapState(file, wslExec));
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
