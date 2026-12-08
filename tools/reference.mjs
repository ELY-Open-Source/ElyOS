// Usage: node tools/reference.mjs [--capture [--runs N]]. Starts the comparison-only VM of reference/ (the caelestia shell on NixOS + Hyprland) in a window; --capture boots it headless, walks its surfaces and writes screenshots and frame sequences to .cache/reference/<surface>/; --runs N does that N times, each in a fresh VM, to .cache/reference/runs/<run>/<surface>/, and writes the sequences' moments over the runs to .cache/reference/runs/summary.json.
import { spawn, spawnSync } from "node:child_process";
import { rmSync, writeFileSync } from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { exitAfterOutput, keepOutputErrors, NODE_ATTR } from "./lib/preview.mjs";
import { parseReferenceArgs, REFERENCE_VM_ATTR, summarizeRuns } from "./lib/reference.mjs";

const worktree = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
keepOutputErrors();
const options = parseReferenceArgs(process.argv.slice(2));

// Imported only here: lib/paths.mjs asks git for the repository, which a Windows worktree's .git cannot answer inside WSL.
async function build(attr) {
  const { nixCommand } = await import("./lib/nix.mjs");
  const { lockedFlakeArgs } = await import("./lib/verify.mjs");
  const [cmd, argv] = nixCommand(lockedFlakeArgs(["build", "--no-link", "--print-out-paths", attr]), worktree);
  const res = spawnSync(cmd, argv, { stdio: ["inherit", "pipe", "inherit"], encoding: "utf8", env: { ...process.env, WSL_UTF8: "1" } });
  if (res.error) throw res.error;
  if (res.status !== 0) throw new Error(`nix build ${attr} exited with ${res.status ?? res.signal}`);
  return res.stdout.trim();
}

/** Captures runs times, each in a fresh VM, then writes the moments of every sequence over the runs; stops at the first run that fails. */
async function captureRuns(vm, runs, reference, readSequences, scenes) {
  const root = path.join(worktree, ".cache", "reference", "runs");
  rmSync(root, { recursive: true, force: true });
  const dirs = [];
  for (let run = 1; run <= runs; run++) {
    console.log(`[reference] run ${run} of ${runs}`);
    const outDir = path.join(root, String(run));
    const code = await reference(vm, worktree, { capture: true, scenes, outDir });
    if (code !== 0) {
      console.error(`[reference] run ${run} of ${runs} exited with ${code}`);
      return code;
    }
    dirs.push(outDir);
  }
  const summary = path.join(root, "summary.json");
  writeFileSync(summary, `${JSON.stringify(summarizeRuns(dirs.map(readSequences)), null, 2)}
`);
  console.log(`[reference] ${runs} runs; moments over them: ${summary}`);
  return 0;
}

async function runInWsl() {
  const { DEV_USER, DISTRO, toWslPath } = await import("./lib/paths.mjs");
  const vm = await build(REFERENCE_VM_ATTR);
  const node = await build(NODE_ATTR);
  const argv = [
    "-d", DISTRO, "-u", DEV_USER, "--cd", toWslPath(worktree), "-e",
    "/run/current-system/sw/bin/env", "PATH=/run/wrappers/bin:/run/current-system/sw/bin",
    `${node}/bin/node`, "tools/reference.mjs", "--vm", vm, ...(options.capture ? ["--capture"] : []), ...(options.runs ? ["--runs", String(options.runs)] : []),
  ];
  const child = spawn("wsl.exe", argv, { stdio: "inherit" });
  return new Promise((resolve, reject) => {
    child.once("error", reject);
    child.once("exit", (status) => resolve(status === 0 ? 0 : 1));
  });
}

if (process.platform === "win32") {
  await exitAfterOutput(await runInWsl());
} else if (process.platform === "linux") {
  const { readSequences, reference } = await import("./lib/reference-run.mjs");
  const { captureAll } = await import("./lib/reference-scenes.mjs");
  const vm = options.vm ?? (await build(REFERENCE_VM_ATTR));
  await exitAfterOutput(options.runs ? await captureRuns(vm, options.runs, reference, readSequences, captureAll) : await reference(vm, worktree, { capture: options.capture, scenes: captureAll }));
} else {
  console.error(`reference: the VM is x86_64-linux and needs KVM; ${process.platform} cannot run it`);
  await exitAfterOutput(1);
}
