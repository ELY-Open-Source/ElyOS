// Gate: runs every check of the flake in the caller's directory, stage by stage; exit code 0 means done.
import { spawnSync } from "node:child_process";
import { readdirSync } from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { nixCommand } from "./lib/nix.mjs";
import { hostFeatures, KEPT_OUT, lockedFlakeArgs, planChecks, STAGES, trackedForbidden } from "./lib/verify.mjs";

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

const tracked = trackedForbidden(process.cwd());
if (tracked.length) {
  console.log(`verify: FAIL, git tracks files under ${KEPT_OUT.join(", ")}, which must stay out of the Nix store:`);
  for (const f of tracked) console.log(`  ${f}`);
  process.exit(1);
}

const system = nixJson(["eval", "--impure", "--json", "--expr", "builtins.currentSystem"]);
const features = hostFeatures(
  nixJson(["config", "show", "--json"])["system-features"].value,
  nixJson(["eval", "--impure", "--json", "--expr", 'builtins.pathExists "/dev/kvm"']),
);
const checks = nixJson(
  lockedFlakeArgs([
    "eval", "--json", ".#checks", "--apply",
    "builtins.mapAttrs (system: builtins.mapAttrs (name: check: check.requiredSystemFeatures or [ ]))",
  ]),
);
const plan = planChecks({ checks, system, features });

const libDir = path.join(toolsDir, "lib");
const nodeTests = readdirSync(libDir).filter((f) => f.endsWith(".test.mjs")).map((f) => path.join(libDir, f));
const hostChecks = {
  test: [{ name: "node-test", run: () => spawn(process.execPath, ["--test", ...nodeTests], false).status === 0 }],
};

let failed = false;
const report = (name, ok) => {
  console.log(`  ${name}: ${ok ? "ok" : "FAIL"}`);
  failed ||= !ok;
};

console.log(`system ${system}, features: ${features.join(" ")}`);
for (const stage of STAGES) {
  console.log(`== ${stage}`);
  const entries = plan.filter((p) => p.stage === stage);
  const host = hostChecks[stage] ?? [];
  if (stage === "run") console.log("  SKIP(不适用): the real run is wired in by T6");
  else if (!entries.length && !host.length) console.log("  SKIP(不适用): this stage has no checks yet");
  for (const entry of entries) {
    if (entry.skip) {
      console.log(`  ${entry.name}: SKIP(不适用): ${entry.skip}`);
      if (noSkip) report(`${entry.name} (ELY_VERIFY_NO_SKIP=1 forbids skipping)`, false);
      continue;
    }
    report(entry.name, nix(lockedFlakeArgs(["build", "--no-link", "--print-build-logs", `.#checks.${system}.${entry.name}`])).status === 0);
  }
  for (const check of host) report(check.name, check.run());
  if (failed) {
    console.log(`verify: FAIL in stage ${stage}`);
    process.exit(1);
  }
}
console.log("verify: ok");
