// Creates or updates the shared `elyos` WSL2 distro (NixOS-WSL) for development. Safe to re-run.
import { existsSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import { downloadVerified } from "./lib/download.mjs";
import { cacheDir, DEV_USER, DISTRO, distroDir, envDir, swapFile } from "./lib/paths.mjs";
import { log, run } from "./lib/run.mjs";
import { findDistro, wslExec, wslTerminate } from "./lib/wsl.mjs";
import { encodeWslPath, setIniValue } from "./lib/wslconfig.mjs";

const NIXOS_WSL_RELEASE = "2611.7.3";
const IMAGE_URL = `https://github.com/nix-community/NixOS-WSL/releases/download/${NIXOS_WSL_RELEASE}/nixos.wsl`;
const STATE_VERSION = "26.11";

const CONFIGURATION = `{ ... }:

{
  imports = [ <nixos-wsl/modules> ];

  wsl.enable = true;
  wsl.defaultUser = "${DEV_USER}";

  users.users.${DEV_USER} = {
    uid = 1000;
    extraGroups = [ "kvm" ];
  };

  nix.settings.experimental-features = [ "nix-command" "flakes" ];

  system.stateVersion = "${STATE_VERSION}";
}
`;

if (process.platform !== "win32") {
  throw new Error("setup-env.mjs provisions the WSL distro and only runs on Windows; on Linux/macOS install Nix with flakes enabled directly");
}

function ensureSwapFile() {
  const configPath = path.join(os.homedir(), ".wslconfig");
  const before = existsSync(configPath) ? readFileSync(configPath, "utf8") : "";
  const after = setIniValue(before, "wsl2", "swapFile", encodeWslPath(swapFile));
  if (after === before) {
    log(`${configPath}: swapFile already ${swapFile}`);
    return false;
  }
  writeFileSync(configPath, after);
  log(`${configPath}: set [wsl2] swapFile=${swapFile}`);
  return true;
}

async function ensureDistro() {
  const existing = findDistro();
  if (existing) {
    log(`distro ${DISTRO} already registered at ${existing.BasePath}`);
    if (path.resolve(existing.BasePath).toLowerCase() !== path.resolve(distroDir).toLowerCase()) {
      throw new Error(`distro ${DISTRO} is at ${existing.BasePath}, expected ${distroDir}; unregister it manually to move it`);
    }
    return;
  }
  const image = await downloadVerified(IMAGE_URL, cacheDir);
  log(`importing ${DISTRO} into ${distroDir}`);
  run("wsl.exe", ["--import", DISTRO, distroDir, image, "--version", "2"]);
}

function ensureConfiguration() {
  const target = "/etc/nixos/configuration.nix";
  if (wslExec("root", ["cat", target], { capture: true }) !== CONFIGURATION) {
    log(`writing ${target}`);
    wslExec("root", ["sh", "-c", `cat > ${target}`], { input: CONFIGURATION });
  }
  log("nixos-rebuild boot");
  wslExec("root", ["bash", "-lc", "nixos-rebuild boot"]);
  const current = wslExec("root", ["readlink", "-f", "/run/current-system"], { capture: true }).trim();
  const next = wslExec("root", ["readlink", "-f", "/nix/var/nix/profiles/system"], { capture: true }).trim();
  if (current === next) {
    log(`system generation unchanged: ${current}`);
    return;
  }
  // Activation sequence from NixOS-WSL docs (how-to/change-username): terminate, boot once as root, terminate.
  log(`activating ${next}`);
  wslTerminate();
  wslExec("root", ["true"]);
  wslTerminate();
  const active = wslExec("root", ["readlink", "-f", "/run/current-system"], { capture: true }).trim();
  if (active !== next) throw new Error(`expected active system ${next}, got ${active}`);
}

function verify() {
  const user = wslExec(null, ["id", "-un"], { capture: true }).trim();
  if (user !== DEV_USER) throw new Error(`default user of ${DISTRO} is ${user}, expected ${DEV_USER}`);
  wslExec(DEV_USER, ["test", "-r", "/dev/kvm", "-a", "-w", "/dev/kvm"]);
  const features = wslExec(DEV_USER, ["nix", "config", "show", "experimental-features"], {
    capture: true,
  }).trim();
  for (const f of ["nix-command", "flakes"]) {
    if (!features.split(/\s+/).includes(f)) throw new Error(`nix experimental feature ${f} not enabled: ${features}`);
  }
  const version = wslExec(DEV_USER, ["nix", "--version"], { capture: true }).trim();
  log(`ok: default user ${user}, /dev/kvm read/write, experimental-features = ${features}, ${version}`);
}

mkdirSync(envDir, { recursive: true });
if (ensureSwapFile()) {
  log("wsl --shutdown so the new swapFile takes effect (stops every running WSL distro)");
  run("wsl.exe", ["--shutdown"]);
}
await ensureDistro();
ensureConfiguration();
verify();
