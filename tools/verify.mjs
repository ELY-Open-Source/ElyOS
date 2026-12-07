// Gate: runs every check of the flake in the caller's directory, stage by stage; exit code 0 means done.
import { spawnSync } from "node:child_process";
import { readdirSync } from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { nixCommand } from "./lib/nix.mjs";

const STAGES = ["lint", "type", "build", "test", "run", "rule"];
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
  if (res.status !== 0) throw new Error(`nix ${args.join(" ")} exited with ${res.status}`);
  return JSON.parse(res.stdout);
}

const system = nixJson(["eval", "--impure", "--json", "--expr", "builtins.currentSystem"]);
const allChecks = nixJson(["eval", "--json", ".#checks", "--apply", `c: if c ? "${system}" then builtins.attrNames c."${system}" else null`]);

/** Extra checks that run outside nix, per stage. */
const libDir = path.join(toolsDir, "lib");
const nodeTests = readdirSync(libDir).filter((f) => f.endsWith(".test.mjs")).map((f) => path.join(libDir, f));
const hostChecks = {
  test: [{ name: "node-test", run: () => spawn(process.execPath, ["--test", ...nodeTests], false).status === 0 }],
};

let failed = false;
const skip = (reason, cannotRun) => {
  console.log(`  SKIP(不适用): ${reason}`);
  if (cannotRun && noSkip) {
    console.log("  FAIL: ELY_VERIFY_NO_SKIP=1 forbids skipping a stage that cannot run here");
    failed = true;
  }
};

for (const stage of STAGES) {
  console.log(`== ${stage}`);
  if (stage === "run") {
    skip("the real run is wired in by T6", false);
  } else {
    const names = allChecks === null ? [] : allChecks.filter((n) => n.startsWith(`${stage}-`));
    const host = hostChecks[stage] ?? [];
    if (allChecks === null) skip(`the flake has no checks for ${system}`, true);
    else if (!names.length && !host.length) skip("this stage has no checks yet", false);
    for (const name of names) {
      const ok = nix(["build", "--no-link", "--print-build-logs", `.#checks.${system}.${name}`]).status === 0;
      console.log(`  ${name}: ${ok ? "ok" : "FAIL"}`);
      failed ||= !ok;
    }
    for (const check of host) {
      const ok = check.run();
      console.log(`  ${check.name}: ${ok ? "ok" : "FAIL"}`);
      failed ||= !ok;
    }
  }
  if (failed) {
    console.log(`verify: FAIL in stage ${stage}`);
    process.exit(1);
  }
}
console.log("verify: ok");
