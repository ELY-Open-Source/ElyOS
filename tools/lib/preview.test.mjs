import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { readFileSync } from "node:fs";
import path from "node:path";
import { test } from "node:test";
import * as P from "./preview.mjs";

test("arguments: --selftest, and the internal --vm and --changes-on-stdin; anything else is an error", () => {
  assert.deepEqual(P.parseArgs([]), { selftest: false, vm: null, changesOnStdin: false });
  assert.deepEqual(P.parseArgs(["--selftest", "--vm", "/nix/store/x-vm", "--changes-on-stdin"]), {
    selftest: true,
    vm: "/nix/store/x-vm",
    changesOnStdin: true,
  });
  assert.throws(() => P.parseArgs(["--vm"]), /unknown argument --vm/);
  assert.throws(() => P.parseArgs(["--fast"]), /unknown argument --fast/);
});

test("each mode of each worktree keeps its files under its own .vm/<mode>/", () => {
  const a = P.vmLayout("/mnt/e/ELYOS/.cindy-worktrees/a", "selftest");
  const b = P.vmLayout("/mnt/e/ELYOS/.cindy-worktrees/b", "selftest");
  const preview = P.vmLayout("/mnt/e/ELYOS/.cindy-worktrees/a", "preview");
  assert.deepEqual(a, {
    dir: "/mnt/e/ELYOS/.cindy-worktrees/a/.vm/selftest",
    disk: "/mnt/e/ELYOS/.cindy-worktrees/a/.vm/selftest/disk.qcow2",
    tmp: "/mnt/e/ELYOS/.cindy-worktrees/a/.vm/selftest/tmp",
    agentSocket: "/mnt/e/ELYOS/.cindy-worktrees/a/.vm/selftest/tmp/qga.sock",
    log: "/mnt/e/ELYOS/.cindy-worktrees/a/.vm/selftest.log",
    shellCopy: "/mnt/e/ELYOS/.cindy-worktrees/a/.vm/selftest/shell",
    flakeCopy: "/mnt/e/ELYOS/.cindy-worktrees/a/.vm/selftest/flake",
    lock: "/mnt/e/ELYOS/.cindy-worktrees/a/.vm/selftest.lock",
  });
  for (const key of Object.keys(a)) {
    assert.notEqual(a[key], b[key]);
    assert.notEqual(a[key], preview[key]);
  }
});

test("the lock of a mode lies outside the directory that a new run of that mode clears", () => {
  const layout = P.vmLayout("/w x/中文", "selftest");
  assert.equal(layout.lock.startsWith(`${layout.dir}/`), false);
  assert.equal(path.posix.dirname(layout.lock), path.posix.dirname(layout.dir));
});

test("the run script's environment points disk and shared shell/ into the layout; TMPDIR is the run script's working directory", () => {
  const layout = P.vmLayout("/w", "preview");
  // The run script passes $TMPDIR-based socket paths to QEMU unquoted; "." keeps them free of spaces and short.
  assert.deepEqual(P.vmEnv(layout, "/w/shell", false), {
    NIX_DISK_IMAGE: "/w/.vm/preview/disk.qcow2",
    TMPDIR: ".",
    USE_TMPDIR: "1",
    ELY_PREVIEW_SHELL: "/w/shell",
    QEMU_OPTS: "",
  });
  assert.equal(P.vmEnv(layout, "/w/shell", true).QEMU_OPTS, "-display none");
});

test("watch events become / paths under the prefix; events outside it are dropped; unnamed events mean everything", () => {
  assert.equal(P.changedPath("modules\\background\\Background.qml", ""), "modules/background/Background.qml");
  assert.equal(P.changedPath("selftest\\shell\\shell.qml", "selftest/shell"), "shell.qml");
  assert.equal(P.changedPath("selftest/shell", "selftest/shell"), ".");
  assert.equal(P.changedPath("selftest\\disk.qcow2", "selftest/shell"), null);
  assert.equal(P.changedPath("selftest/shellfish/x", "selftest/shell"), null);
  assert.equal(P.changedPath(null, "selftest/shell"), ".");
});

test("the directory to copy is the changed directory itself, else the nearest existing parent", () => {
  const dirs = new Set(["modules", "modules/background"]);
  const isDir = (dir) => dirs.has(dir);
  assert.equal(P.syncDir("modules/background/Background.qml", isDir), "modules/background");
  assert.equal(P.syncDir("modules/background", isDir), "modules/background");
  assert.equal(P.syncDir("modules/gone/deeper/x.qml", isDir), "modules");
  assert.equal(P.syncDir("shell.qml", isDir), ".");
  assert.equal(P.syncDir(".", isDir), ".");
});

test("the guest copy command compares content, writes files in place, once per directory, and copies everything when asked to", () => {
  const rsync = "flock /run/ely-preview.lock rsync --recursive --times --checksum --delete --mkpath --inplace";
  assert.equal(
    P.guestSyncCommand(["modules/background", "modules/background", "state"]),
    `${rsync} '/mnt/ely-shell/modules/background/' '/run/ely-preview/shell/modules/background/'` +
      ` && ${rsync} '/mnt/ely-shell/state/' '/run/ely-preview/shell/state/'`,
  );
  assert.equal(P.guestSyncCommand(["state", "."]), `${rsync} '/mnt/ely-shell/' '/run/ely-preview/shell/'`);
});

test("the guest copy command and the VM's boot-time copy take the same lock, so they never write the guest copy at once", () => {
  const nix = readFileSync(new URL("../../hosts/vm/preview.nix", import.meta.url), "utf8");
  assert.ok(nix.includes(`flock ${P.GUEST_COPY_LOCK} rsync `), `hosts/vm/preview.nix copies without flock ${P.GUEST_COPY_LOCK}`);
});

test("guest commands run under bash with the system PATH; user commands drop to the user without a PAM session", () => {
  assert.deepEqual(P.guestRoot("true"), ["/run/current-system/sw/bin/bash", "-c", "export PATH=/run/wrappers/bin:/run/current-system/sw/bin; true"]);
  const [, , command] = P.guestUser("ely", "echo 'hi'");
  assert.match(command, /^export PATH=\S+; setpriv --reuid=ely --regid=\$\(id -g ely\) --init-groups -- bash -c '/);
  assert.match(command, /WAYLAND_DISPLAY=wayland-1 QS_CONFIG_PATH=\/etc\/ely\/shell; echo '\\''hi'\\''' 2>&1$/);
});

test("shellQuote survives single quotes", () => {
  assert.equal(P.shellQuote("it's"), `'it'\\''s'`);
});

test("oneLine accepts exactly one terminated line", () => {
  assert.equal(P.oneLine("Virtual-1\n"), "Virtual-1");
  assert.equal(P.oneLine("\n"), "");
  assert.equal(P.oneLine("a\nb\n"), null);
  assert.equal(P.oneLine("a"), null);
});

test("ipcTargets lists targets sorted and rejects other output", () => {
  const show = "target bar\n  function toggle(): void\ntarget background\n  property paused: bool\n  signal shownChanged()\n";
  assert.deepEqual(P.ipcTargets(show), ["background", "bar"]);
  assert.equal(P.ipcTargets("Not ready to accept queries yet.\n"), null);
  assert.equal(P.TARGETS.length, 9);
});

test("layerNamespaces reads every layer of every monitor", () => {
  const json = JSON.stringify({
    "Virtual-1": { levels: { 0: [{ namespace: "ely-background" }], 2: [{ namespace: "ely-bar" }, { namespace: "ely-osd" }] } },
  });
  assert.deepEqual(P.layerNamespaces(json), ["ely-background", "ely-bar", "ely-osd"]);
});

test("replaceOnce insists on exactly one occurrence", () => {
  assert.equal(P.replaceOnce("a: false", "false", "true", "f"), "a: true");
  assert.throws(() => P.replaceOnce("false false", "false", "true", "f"), /found 2/);
  assert.throws(() => P.replaceOnce("x", "false", "true", "f"), /found 0/);
});

test("exitAfterOutput exits with the code only once a slowly read stdout and stderr have taken everything", async () => {
  const lib = new URL("./preview.mjs", import.meta.url).href;
  const code = `import { exitAfterOutput } from ${JSON.stringify(lib)};
process.stdout.write(Buffer.alloc(1 << 20, 120));
process.stderr.write(Buffer.alloc(1 << 20, 121));
await exitAfterOutput(3);`;
  const child = spawn(process.execPath, ["--input-type=module", "-e", code], { stdio: ["ignore", "pipe", "pipe"] });
  // A slow reader: one chunk each 20 ms, so the pipes stay full.
  const read = (stream) =>
    new Promise((resolve) => {
      const chunks = [];
      stream.on("data", (chunk) => {
        chunks.push(chunk);
        stream.pause();
        setTimeout(() => stream.resume(), 20);
      });
      stream.once("end", () => resolve(Buffer.concat(chunks)));
    });
  const [status, out, err] = await Promise.all([new Promise((resolve) => child.once("exit", (exit, signal) => resolve(exit ?? signal))), read(child.stdout), read(child.stderr)]);
  assert.equal(out.length, 1 << 20);
  assert.equal(out.every((byte) => byte === 120), true);
  assert.equal(err.length, 1 << 20, err.subarray(0, 200).toString());
  assert.equal(status, 3);
});

test("change lines carry their kind and the path as is, spaces included; other lines are rejected", () => {
  for (const [kind, rel] of [
    ["shell", "modules/bar/Bar.qml"],
    ["config", "design/tokens.json"],
    ["shell", "a b/c d.qml"],
    ["config", "."],
  ]) {
    const line = P.changeLine(kind, rel);
    assert.equal(line.endsWith("\n"), true);
    assert.deepEqual(P.parseChangeLine(line.slice(0, -1)), { kind, rel });
  }
  assert.throws(() => P.parseChangeLine("modules/bar/Bar.qml"), /not a change line/);
  assert.throws(() => P.parseChangeLine("nix design/tokens.json"), /not a change line/);
});

test("an output tail keeps at most maxBytes and gives the last whole lines of what was pushed, however it arrives", () => {
  // Deterministic pseudo-random output in random chunks: lines of any length, some longer than everything kept.
  let seed = 11;
  const random = (n) => {
    seed = (seed * 1103515245 + 12345) % 2 ** 31;
    return Math.floor((seed / 2 ** 31) * n);
  };
  for (let round = 0; round < 200; round++) {
    const [maxBytes, maxLines] = [1 + random(300), 1 + random(12)];
    const lines = Array.from({ length: random(40) }, (_, i) => `${i}:${"x".repeat(random(i % 7 === 0 ? 600 : 40))}`);
    const text = lines.map((line) => `${line}\n`).join("");
    const tail = new P.OutputTail(maxBytes, maxLines);
    for (let at = 0; at < text.length; ) {
      const next = at + 1 + random(80);
      tail.push(text.slice(at, next));
      at = next;
    }
    const got = tail.lines();
    assert.ok(got.length <= maxLines, JSON.stringify({ maxLines, got }));
    assert.ok(Buffer.byteLength(got.join("\n")) <= maxBytes, JSON.stringify({ maxBytes, got }));
    // Whole lines, the last ones, in order: what fits of the end.
    assert.deepEqual(got, lines.slice(lines.length - got.length));
    const fit = [];
    for (const line of [...lines].reverse()) {
      if (fit.length === maxLines || Buffer.byteLength([line, ...fit].join("\n")) + 1 > maxBytes) break;
      fit.unshift(line);
    }
    assert.ok(got.length >= fit.length, JSON.stringify({ maxBytes, maxLines, got, fit }));
  }
});

/** A build that test code finishes with finish(result); cancelled tells whether it was cancelled. */
function fakeBuild() {
  const done = Promise.withResolvers();
  const build = { result: done.promise, cancelled: false, finish: done.resolve };
  build.cancel = () => {
    build.cancelled = true;
    done.resolve({ ok: false, lines: ["cancelled"] });
  };
  return build;
}

test("rebuilds run one build at a time; a change during a build outdates it, and only the build after it reports", async () => {
  const builds = [];
  const results = [];
  const rebuilds = new P.Rebuilds(
    () => {
      builds.push(fakeBuild());
      return builds.at(-1);
    },
    (result) => results.push(result),
  );
  rebuilds.changed();
  rebuilds.changed();
  rebuilds.changed();
  assert.equal(builds.length, 1, "one build at a time");
  builds[0].finish({ ok: true, path: "/nix/store/old" });
  await builds[0].result;
  await Promise.resolve();
  assert.equal(builds.length, 2, "the changes during the first build start another");
  assert.deepEqual(results, [], "the outdated build does not report");
  builds[1].finish({ ok: false, lines: ["error: syntax error"] });
  await builds[1].result;
  await Promise.resolve();
  assert.deepEqual(results, [{ ok: false, lines: ["error: syntax error"] }]);
  rebuilds.changed();
  builds[2].finish({ ok: true, path: "/nix/store/new" });
  await builds[2].result;
  await Promise.resolve();
  assert.deepEqual(results.at(-1), { ok: true, path: "/nix/store/new" });
  assert.equal(builds.length, 3);
});

test("closing rebuilds cancels the running build, drops its result and starts no other", async () => {
  const builds = [];
  const results = [];
  const rebuilds = new P.Rebuilds(
    () => {
      builds.push(fakeBuild());
      return builds.at(-1);
    },
    (result) => results.push(result),
  );
  rebuilds.changed();
  rebuilds.changed();
  rebuilds.close();
  assert.equal(builds[0].cancelled, true);
  await builds[0].result;
  await Promise.resolve();
  rebuilds.changed();
  assert.equal(builds.length, 1);
  assert.deepEqual(results, []);
});
