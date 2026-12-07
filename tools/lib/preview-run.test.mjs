import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { cpSync, existsSync, mkdirSync, readFileSync, rmSync, statSync, writeFileSync } from "node:fs";
import path from "node:path";
import { after, test } from "node:test";
import { fileURLToPath } from "node:url";
import { pollUntil } from "./poll.mjs";
import { FLAKE_SOURCES, vmLayout } from "./preview.mjs";
import { buildSystem, GuestSync, preview, SystemSwitch, selftest } from "./preview-run.mjs";
import { groupAlive, supervise } from "./vm-supervisor.mjs";

/** An agent whose exec fails as a client does once a reply went missing. */
function brokenAgent() {
  const error = new Error("guest agent did not answer guest-exec-status within 30000 ms; later replies cannot be matched to requests");
  return { broken: error, exec: async () => Promise.reject(error) };
}

test("a sync failure that leaves the guest agent unusable is fatal; other failures are only reported", async () => {
  const errors = [];
  const fatal = [];
  const sync = new GuestSync("/w/shell", (error) => errors.push(error.message), (error) => fatal.push(error.message));
  sync.attach(brokenAgent());
  await sync.idle();
  assert.equal(fatal.length, 1);
  assert.match(fatal[0], /copying \. of shell\/ into the guest failed: .*later replies cannot be matched/);

  const reported = [];
  const fatal2 = [];
  const failing = new GuestSync("/w/shell", (error) => reported.push(error.message), (error) => fatal2.push(error.message));
  failing.attach({ broken: null, exec: async () => ({ code: 23, stdout: "rsync: some files vanished\n" }) });
  await failing.idle();
  assert.deepEqual(fatal2, []);
  assert.match(reported[0], /exited with 23: rsync: some files vanished/);
});

// Real processes: the VM supervisor needs flock(1), process groups and sessions, which are Linux.
const linuxOnly = process.platform === "linux" ? {} : { skip: "the VM supervisor's flock(1), process groups and sessions are Linux" };
const repo = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..", "..");
const work = path.join(repo, ".cache", `preview-run-test-${process.pid}`);
after(() => rmSync(work, { recursive: true, force: true }));

/** Stands in for a worktree's FLAKE_SOURCES, each file or directory with content of its own, which a self-test copies. */
function fakeSources(worktree) {
  for (const name of FLAKE_SOURCES) {
    if (name.includes(".")) {
      mkdirSync(worktree, { recursive: true });
      writeFileSync(path.join(worktree, name), `${name}\n`);
    } else {
      mkdirSync(path.join(worktree, name, "sub"), { recursive: true });
      writeFileSync(path.join(worktree, name, "sub", "file"), `${name}\n`);
    }
  }
}

const injected = () => {
  throw Object.assign(new Error("injected failure: no space left on device"), { code: "ENOSPC" });
};
// A missing VM build fails where the run script is looked up.
const failures = [
  ["removing the old sockets", { rmSync: injected }, /injected failure/],
  ["creating directories", { mkdirSync: injected }, /injected failure/],
  ["finding the run script", {}, /ENOENT.*no-vm\/bin/],
];

for (const [mode, run] of [
  ["preview", preview],
  ["selftest", selftest],
]) {
  for (const [step, io, reason] of failures) {
    test(`${mode} that fails at ${step} ends at once with 1, reports it once and frees the lock`, { ...linuxOnly, timeout: 30000 }, async (t) => {
      const worktree = path.posix.join(work, `${mode}-${step.replaceAll(" ", "-")}`);
      fakeSources(worktree);
      writeFileSync(path.join(worktree, "shell", "shell.qml"), "");
      const logged = [];
      t.mock.method(console, "log", (line) => logged.push(line));
      t.mock.method(process.stderr, "write", (chunk, ...rest) => {
        logged.push(String(chunk));
        rest.find((arg) => typeof arg === "function")?.();
        return true;
      });
      assert.equal(await run(path.posix.join(work, "no-vm"), worktree, false, io), 1);
      t.mock.restoreAll();
      const failed = logged.filter((line) => /FAIL|cannot start/.test(line));
      assert.equal(failed.length, 1, logged.join("\n"));
      assert.match(failed[0], reason);
      assert.ok(failed[0].endsWith(`; see ${vmLayout(worktree, mode).log}\n`), failed[0]);
      await lockFree(vmLayout(worktree, mode).lock);
    });
  }
}

/** Resolves once a new supervisor can take lock, which it then gives back. */
const lockFree = (lock) =>
  pollUntil(
    async () => {
      const next = supervise({ lock, busy: "busy", log: `${lock}.probe.log` });
      try {
        await next.locked();
      } catch (error) {
        if (error.message !== "busy") throw error;
        return false;
      }
      next.stop();
      await next.finished();
      return true;
    },
    { timeoutMs: 20000, intervalMs: 100, what: `${lock} to be free` },
  );

/** The state letter of process pid in /proc/<pid>/stat. */
const processState = (pid) => readFileSync(`/proc/${pid}/stat`, "utf8").split(" ")[2];

for (const reader of ["stops reading", "closes"]) {
  test(`when the caller of the tool ${reader} its output while the VM writes byte by byte, stdin's end still ends the VM's processes and frees the lock`, { ...linuxOnly, timeout: 60000 }, async () => {
    // A copy of tools/ in its own worktree, so that its preview lock and VM files are not this worktree's.
    const worktree = path.join(work, `reader-${reader.replace(" ", "-")}`);
    cpSync(path.join(repo, "tools"), path.join(worktree, "tools"), { recursive: true });
    mkdirSync(path.join(worktree, "shell"), { recursive: true });
    writeFileSync(path.join(worktree, "shell", "shell.qml"), "");
    const vm = path.join(worktree, "fake-vm");
    const pidFile = path.join(worktree, "vm.pid");
    mkdirSync(path.join(vm, "bin"), { recursive: true });
    // Stands in for the run script: one byte per write, on and on, on stderr, where the supervisor logs too; it sleeps only while a write waits.
    writeFileSync(path.join(vm, "bin", "run-fake-vm"), `#!/bin/sh\necho $$ > ${JSON.stringify(pidFile)}\nwhile :; do printf y >&2; done\n`, { mode: 0o755 });
    const tool = spawn(process.execPath, [path.join(worktree, "tools", "preview.mjs"), "--vm", vm, "--changes-on-stdin"], { cwd: worktree, stdio: ["pipe", "pipe", "pipe"] });
    if (reader === "closes") {
      tool.stdout.destroy();
      tool.stderr.destroy();
    }
    const exited = new Promise((resolve) => tool.once("exit", (code, signal) => resolve(code ?? signal)));
    await pollUntil(() => existsSync(pidFile) && readFileSync(pidFile, "utf8").endsWith("\n"), { timeoutMs: 20000, intervalMs: 20, what: "the VM to start" });
    const pid = Number(readFileSync(pidFile, "utf8"));
    const log = vmLayout(worktree, "preview").log;
    // Under way once its writes wait (the output is a pipe nobody empties) or 4 KiB, more than a pipe takes in one write, has reached a file.
    await pollUntil(() => processState(pid) === "S" || (existsSync(log) && statSync(log).size >= 4096), { timeoutMs: 20000, intervalMs: 20, what: "the VM's writes to be under way" });
    tool.stdin.end();
    await lockFree(vmLayout(worktree, "preview").lock);
    assert.equal(groupAlive(pid), false);
    tool.stdout.destroy();
    tool.stderr.destroy();
    await exited;
  });
}

test("a preview that cannot watch a configuration directory fails and leaves no watcher open", { ...linuxOnly, timeout: 60000 }, async (t) => {
  const worktree = path.posix.join(work, "no-modules");
  fakeSources(worktree);
  rmSync(path.join(worktree, "hosts"), { recursive: true });
  const watchers = () => process.getActiveResourcesInfo().filter((name) => name === "FSEventWrap").length;
  const open = watchers();
  const written = [];
  t.mock.method(console, "log", () => {});
  t.mock.method(process.stderr, "write", (chunk, ...rest) => {
    written.push(String(chunk));
    rest.find((arg) => typeof arg === "function")?.();
    return true;
  });
  const code = await preview(path.posix.join(work, "no-vm"), worktree, false);
  t.mock.restoreAll();
  assert.equal(code, 1);
  assert.match(written.join(""), /^\[preview\] preview: FAIL: ENOENT: .*hosts'/);
  assert.equal(watchers(), open);
});

test("a failure before the VM starts frees the lock before its report is written, also while stderr takes nothing", { ...linuxOnly, timeout: 60000 }, async (t) => {
  const worktree = path.posix.join(work, "slow-report");
  fakeSources(worktree);
  const lock = vmLayout(worktree, "preview").lock;
  const written = [];
  const held = [];
  const locked = Promise.withResolvers();
  t.mock.method(console, "log", (line) => line.startsWith("[preview] locked ") && locked.resolve());
  t.mock.method(process.stderr, "write", (chunk, ...rest) => {
    written.push(String(chunk));
    held.push(rest.find((arg) => typeof arg === "function"));
    return true;
  });
  let code = null;
  const run = preview(path.posix.join(work, "no-vm"), worktree, false, { rmSync: injected }).then((value) => {
    code = value;
  });
  await locked.promise;
  const freed = await lockFree(lock).catch((error) => error);
  const before = { freed, code };
  for (const done of held.splice(0)) done?.();
  t.mock.method(process.stderr, "write", (chunk, ...rest) => {
    written.push(String(chunk));
    rest.find((arg) => typeof arg === "function")?.();
    return true;
  });
  await run;
  t.mock.restoreAll();
  assert.equal(before.freed, true, String(before.freed));
  assert.equal(before.code, null, "the report waits for stderr");
  assert.equal(code, 1);
  assert.equal(written.join(""), `[preview] preview: FAIL: injected failure: no space left on device; see ${vmLayout(worktree, "preview").log}\n`);
});

for (const [mode, run] of [
  ["preview", preview],
  ["selftest", selftest],
]) {
  test(`a ${mode} whose VM exits by itself with a failure writes why to stderr, with where the VM's output is`, { ...linuxOnly, timeout: 60000 }, async (t) => {
    const worktree = path.posix.join(work, `exits-${mode}`);
    fakeSources(worktree);
    const vm = path.posix.join(worktree, "fake-vm");
    mkdirSync(path.join(vm, "bin"), { recursive: true });
    writeFileSync(path.join(vm, "bin", "run-fake-vm"), "#!/bin/sh\necho vm-said-this >&2\nexit 7\n", { mode: 0o755 });
    const logged = [];
    const written = [];
    t.mock.method(console, "log", (line) => logged.push(line));
    t.mock.method(process.stderr, "write", (chunk, ...rest) => {
      written.push(String(chunk));
      rest.find((arg) => typeof arg === "function")?.();
      return true;
    });
    const code = await run(vm, worktree, false);
    t.mock.restoreAll();
    assert.equal(code, 1);
    const log = vmLayout(worktree, mode).log;
    assert.ok(logged.includes(`[preview] output of the VM and its supervisor: ${log}`), logged.join("\n"));
    assert.equal(written.join(""), `[preview] ${mode}: FAIL: the VM exited with 7; see ${log}\n`);
    assert.match(readFileSync(log, "utf8"), /^vm-said-this\n/);
    if (mode === "selftest") {
      // The self-test edits and rebuilds only this copy, inside the directory each self-test recreates; the worktree's own files stay as they are.
      const copy = vmLayout(worktree, mode).flakeCopy;
      assert.equal(copy.startsWith(`${vmLayout(worktree, mode).dir}/`), true);
      for (const name of FLAKE_SOURCES) {
        const file = name.includes(".") ? name : path.join(name, "sub", "file");
        assert.equal(readFileSync(path.join(copy, file), "utf8"), `${name}\n`);
        assert.equal(readFileSync(path.join(worktree, file), "utf8"), `${name}\n`);
      }
    }
  });
}

/** Writes a stand-in for nix that runs body as a shell script, and returns its path. */
function fakeNix(name, body) {
  const file = path.join(work, "nix", name);
  mkdirSync(path.dirname(file), { recursive: true });
  writeFileSync(file, `#!/bin/sh\n${body}\n`, { mode: 0o755 });
  return file;
}

test("a rebuild reports the store path the build printed, and asks for the preview's system of the flake copy", linuxOnly, async () => {
  const args = path.join(work, "nix-args");
  const command = fakeNix("ok", String.raw`printf '%s\n' "$@" > ` + `${JSON.stringify(args)}; echo "building..." >&2; echo /nix/store/abc-nixos-system`);
  const { result } = buildSystem({ flake: "/w/.vm/preview/flake", prepare: () => {}, command });
  assert.deepEqual(await result, { ok: true, path: "/nix/store/abc-nixos-system" });
  assert.deepEqual(readFileSync(args, "utf8").split("\n").filter(Boolean), [
    "build",
    "--no-link",
    "--print-out-paths",
    "--no-update-lock-file",
    "path:/w/.vm/preview/flake#nixosConfigurations.preview.config.system.build.toplevel",
  ]);
});

test("a failed rebuild keeps only a bounded tail of nix's output, however much it printed, and says how nix ended", linuxOnly, async () => {
  // 1 MiB of numbered lines on stderr, then the error, as a long build log ends.
  const command = fakeNix("fails", `i=0; while [ $i -lt 20000 ]; do echo "line $i of a long build log ................................"; i=$((i + 1)); done >&2; echo "error: syntax error, unexpected ','" >&2; exit 1`);
  const { result } = buildSystem({ flake: "/w/flake", prepare: () => {}, command });
  const failed = await result;
  assert.equal(failed.ok, false);
  assert.equal(failed.lines.at(-1), `${command} build exited with 1`);
  assert.equal(failed.lines.at(-2), "error: syntax error, unexpected ','");
  assert.ok(failed.lines.length <= 61, String(failed.lines.length));
  assert.ok(Buffer.byteLength(failed.lines.join("\n")) <= 16384 + 200);
  assert.match(failed.lines[0], /^line \d+ of a long build log/);
});

test("a rebuild that exits 0 without printing one store path is a failure; so is one whose preparation fails, which then runs nothing", linuxOnly, async () => {
  const quiet = fakeNix("quiet", "echo not a path");
  const odd = await buildSystem({ flake: "/w/flake", prepare: () => {}, command: quiet }).result;
  assert.deepEqual(odd, { ok: false, lines: [`${quiet} build exited with 0 and printed ${JSON.stringify("not a path\n")}`] });
  const ran = path.join(work, "ran");
  const never = fakeNix("never", `touch ${JSON.stringify(ran)}`);
  const unprepared = await buildSystem({
    flake: "/w/flake",
    prepare: () => {
      throw new Error("injected ENOSPC");
    },
    command: never,
  }).result;
  assert.deepEqual(unprepared, { ok: false, lines: ["preparing /w/flake: injected ENOSPC"] });
  assert.equal(existsSync(ran), false);
});

test("cancelling a rebuild ends its nix and reports how it ended", linuxOnly, async () => {
  const pidFile = path.join(work, "nix.pid");
  const command = fakeNix("slow", `echo $$ > ${JSON.stringify(pidFile)}; exec sleep 1000`);
  const build = buildSystem({ flake: "/w/flake", prepare: () => {}, command });
  await pollUntil(() => existsSync(pidFile) && readFileSync(pidFile, "utf8").endsWith("\n"), { timeoutMs: 10000, intervalMs: 20, what: "the fake nix to start" });
  build.cancel();
  assert.deepEqual(await build.result, { ok: false, lines: [`${command} build exited with signal SIGTERM`] });
  assert.throws(() => process.kill(Number(readFileSync(pidFile, "utf8")), 0), { code: "ESRCH" });
});

/** A guest agent that runs nothing: it answers each command by its text, and records what ran. */
function fakeAgent(current) {
  const agent = { broken: null, ran: [], current };
  agent.exec = async (argv) => {
    const command = argv.at(-1);
    agent.ran.push(command);
    if (command.includes("readlink -f /run/current-system")) return { code: 0, stdout: `${agent.current}\n`, stderr: "" };
    const switching = /'(\/nix\/store\/[^']+)\/bin\/switch-to-configuration' test/.exec(command);
    if (switching) agent.current = switching[1];
    if (command.includes("pgrep")) return { code: 1, stdout: "", stderr: "" };
    return { code: 0, stdout: "", stderr: "" };
  };
  return agent;
}

test("system switches wait for the agent, switch only to the latest system built, then reload Hyprland and restart the shell", async () => {
  const errors = [];
  const systems = new SystemSwitch(new AbortController().signal, (error) => errors.push(error.message), (error) => errors.push(`fatal: ${error.message}`));
  systems.built("/nix/store/a-system");
  systems.built("/nix/store/b-system");
  const agent = fakeAgent("/nix/store/old-system");
  systems.attach(agent);
  await systems.idle();
  assert.deepEqual(errors, []);
  assert.equal(agent.current, "/nix/store/b-system");
  const switches = agent.ran.filter((command) => command.includes("switch-to-configuration"));
  assert.equal(switches.length, 1);
  const order = ["switch-to-configuration", "hyprctl -i 0 reload", "pkill -f", "pgrep -f", "ely-shell"].map((part) => agent.ran.findIndex((command) => command.includes(part)));
  assert.deepEqual([...order].sort((x, y) => x - y), order, agent.ran.join("\n"));
  assert.ok(order.every((index) => index >= 0), agent.ran.join("\n"));

  agent.ran.length = 0;
  systems.built("/nix/store/b-system");
  await systems.idle();
  assert.deepEqual(agent.ran.filter((command) => !command.includes("readlink")), [], "the guest already runs it");
});

test("a failed switch is reported and the next system is still switched to; one that broke the agent is fatal and ends switching", async () => {
  const errors = [];
  const fatal = [];
  const systems = new SystemSwitch(new AbortController().signal, (error) => errors.push(error.message), (error) => fatal.push(error.message));
  const agent = fakeAgent("/nix/store/old-system");
  const exec = agent.exec;
  agent.exec = async (argv) => (argv.at(-1).includes("/nix/store/bad-system/") ? { code: 4, stdout: "activation script failed\n", stderr: "" } : exec(argv));
  systems.attach(agent);
  systems.built("/nix/store/bad-system");
  await systems.idle();
  assert.equal(errors.length, 1);
  assert.match(errors[0], /^switching the VM to \/nix\/store\/bad-system failed: .*switch-to-configuration test exited with 4 in the guest: activation script failed/);
  systems.built("/nix/store/good-system");
  await systems.idle();
  assert.equal(agent.current, "/nix/store/good-system");

  agent.broken = new Error("guest agent did not answer");
  agent.exec = async () => Promise.reject(agent.broken);
  systems.built("/nix/store/next-system");
  await systems.idle();
  assert.equal(fatal.length, 1);
  systems.built("/nix/store/later-system");
  await systems.idle();
  assert.equal(fatal.length, 1, "no switch after a fatal one");
});
