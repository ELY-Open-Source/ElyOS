import { spawnSync } from "node:child_process";

export function log(msg) {
  process.stderr.write(`[elyos-env] ${msg}\n`);
}

/** Runs a command; throws with its output if it fails. Returns stdout when capture is set. */
export function run(cmd, args, { capture = false, input, env } = {}) {
  const res = spawnSync(cmd, args, {
    stdio: [input === undefined ? "inherit" : "pipe", capture ? "pipe" : "inherit", capture ? "pipe" : "inherit"],
    input,
    encoding: "utf8",
    env: { ...process.env, WSL_UTF8: "1", ...env },
    maxBuffer: 256 * 1024 * 1024,
  });
  if (res.error) throw res.error;
  if (res.status !== 0) {
    const detail = capture ? `\n${res.stdout}${res.stderr}` : "";
    throw new Error(`${cmd} ${args.join(" ")} exited with ${res.status ?? res.signal}${detail}`);
  }
  return capture ? res.stdout : "";
}
