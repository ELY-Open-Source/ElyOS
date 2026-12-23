// Gate: runs every check of the flake in the caller's directory, stage by stage; exit code 0 means done.
import { spawnSync } from "node:child_process";
import { readdirSync } from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { nixCommand } from "./lib/nix.mjs";
import { DEV_USER, DISTRO, toWslPath } from "./lib/paths.mjs";
import { NODE_ATTR } from "./lib/preview.mjs";
import { absentChecks, EMPTY_STAGE, hostFeatures, lockedFlakeArgs, planBuilds, planChecks, planPackages, planPreviewRun, shardOf, skipReport, STAGES, systemMismatch } from "./lib/verify.mjs";

const noSkip = process.env.ELY_VERIFY_NO_SKIP === "1";
const toolsDir = path.dirname(fileURLToPath(import.meta.url));

function spawn(cmd, argv, capture) {
  const res = spawnSync(cmd, argv, {
    stdio: ["inherit", capture ? "pipe" : "inherit", "inherit"],
    encoding: "utf8",
    env: { ...process.env, WSL_UTF8: "1" },
  });
  if (res.error) throw res.error;
  if (res.status === null) throw new Error(`${cmd} terminated by signal ${res.signal}`);
  return res;
}

function nix(args, capture = false) {
  const [cmd, argv] = nixCommand(args);
  return spawn(cmd, argv, capture);
}

function nixJson(args) {
  const res = nix(args, true);
  if (res.status !== 0) {
    console.log(`verify: FAIL, nix ${args.join(" ")} exited with ${res.status}`);
    process.exit(1);
  }
  return JSON.parse(res.stdout);
}

const system = nixJson(["eval", "--impure", "--json", "--expr", "builtins.currentSystem"]);
const features = hostFeatures(
  nixJson(["config", "show", "--json"])["system-features"].value,
  nixJson(["eval", "--impure", "--json", "--expr", 'builtins.pathExists "/dev/kvm"']),
);
const names = nixJson(lockedFlakeArgs(["eval", "--json", ".#checks", "--apply", "builtins.mapAttrs (system: builtins.attrNames)"]));
const required = names[system]
  ? nixJson(
      lockedFlakeArgs([
        "eval", "--json", `.#checks.${system}`, "--apply",
        // A NixOS test shows what it requires only in its configuration.
        "builtins.mapAttrs (name: check: let f = check.config.requiredFeatures or { }; in builtins.filter (n: builtins.getAttr n f) (builtins.attrNames f))",
      ]),
    )
  : {};
const configs = nixJson(
  lockedFlakeArgs(["eval", "--json", ".#nixosConfigurations", "--apply", "builtins.mapAttrs (name: c: c.pkgs.stdenv.hostPlatform.system)"]),
);
const packages = nixJson(lockedFlakeArgs(["eval", "--json", ".#packages", "--apply", "builtins.mapAttrs (system: builtins.attrNames)"]));
const plan = [...planChecks({ names, system, required, features }), ...planPackages({ packages, system }), ...planBuilds({ configs, system })];
const flakeAttr = (entry) => entry.attr ?? `.#checks.${system}.${entry.name}`;

const libDir = path.join(toolsDir, "lib");
const nodeTests = readdirSync(libDir).filter((f) => f.endsWith(".test.mjs")).map((f) => path.join(libDir, f));
const previewRun = planPreviewRun({ system, features });
// Tests of real Linux processes, which node-test skips on Windows; there they run in the WSL distro instead.
const linuxTests = ["preview-run.test.mjs", "vm-supervisor.test.mjs"];
const nodeTestWsl = {
  name: "node-test-wsl",
  run: () => {
    const node = nix(lockedFlakeArgs(["build", "--no-link", "--print-out-paths", NODE_ATTR]), true);
    if (node.status !== 0) return false;
    const argv = ["-d", DISTRO, "-u", DEV_USER, "--cd", toWslPath(path.join(toolsDir, "..")), "-e", "/run/current-system/sw/bin/env", "PATH=/run/wrappers/bin:/run/current-system/sw/bin"];
    return spawn("wsl.exe", [...argv, `${node.stdout.trim()}/bin/node`, "--test", ...linuxTests.map((f) => `tools/lib/${f}`)], false).status === 0;
  },
};
const hostChecks = {
  test: [
    { name: "node-test", run: () => spawn(process.execPath, ["--test", ...nodeTests], false).status === 0 },
    ...(process.platform === "win32" ? [nodeTestWsl] : []),
  ],
  run: [
    {
      name: "preview-selftest",
      ...previewRun,
      run: () => spawn(process.execPath, [path.join(toolsDir, "preview.mjs"), "--selftest"], false).status === 0,
    },
  ],
};

const shard = process.env.ELY_VERIFY_SHARD;
const all = STAGES.flatMap((stage) => [...plan.filter((p) => p.stage === stage), ...(hostChecks[stage] ?? []).map((c) => ({ ...c, stage }))]);
const mine = shardOf(all, shard);

let failed = false;
const report = (name, ok) => {
  console.log(`  ${name}: ${ok ? "ok" : "FAIL"}`);
  failed ||= !ok;
};

console.log(`system ${system}, features: ${features.join(" ")}${shard ? `, shard ${shard}: ${mine.length} of ${all.length} checks` : ""}`);
if (noSkip) {
  const problems = [systemMismatch(process.env.ELY_VERIFY_SYSTEM, system), ...absentChecks(all, system).map((name) => `${name} is gone, which this CI job has to run`)].filter(Boolean);
  for (const problem of problems) console.log(`verify: FAIL, ${problem}`);
  if (problems.length) process.exit(1);
}
for (const stage of STAGES) {
  console.log(`== ${stage}`);
  const entries = mine.filter((e) => e.stage === stage);
  const skipped = (entry) => {
    const { line, fail } = skipReport(entry, noSkip, system);
    console.log(line);
    if (fail) report(fail, false);
  };
  if (!all.some((e) => e.stage === stage)) skipped(EMPTY_STAGE);
  for (const entry of entries) {
    if (entry.skip) skipped(entry);
    else if (entry.run) report(entry.name, entry.run());
    else report(entry.name, nix(lockedFlakeArgs(["build", "--no-link", "--print-build-logs", flakeAttr(entry)])).status === 0);
  }
  if (failed) {
    console.log(`verify: FAIL in stage ${stage}`);
    process.exit(1);
  }
}
console.log("verify: ok");
