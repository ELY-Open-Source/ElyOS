import assert from "node:assert/strict";
import { createHash, randomUUID } from "node:crypto";
import * as realFs from "node:fs";
import path from "node:path";
import { test } from "node:test";
import { withLock } from "./env.mjs";
import { cacheDir } from "./paths.mjs";
import * as S from "./setup.mjs";
import * as W from "./wsl.mjs";
import { lxssDistros } from "./wsl.mjs";

const DISTRO_DIR = "E:\\ELYOS\\.env\\wsl";
const SWAP = "E:\\ELYOS\\.env\\swap.vhdx";
const GOOD_SWAP = { activeSwaps: 1, fileExists: true, fileBusy: true, defaultBusy: [] };
const IMAGE_CONFIG = '{ ... }: { imports = [ <nixos-wsl/modules> ]; wsl.defaultUser = "nixos"; }\n';
const MEASURED = "MemTotal:        7097916 kB\nSwapTotal:      8388608 kB\n2\n";
const ORIGINAL_WSLCONFIG = "[wsl2]\nmemory=8GB\n";
const EXPECTED_WSLCONFIG = "[wsl2]\nswapFile=E:\\\\ELYOS\\\\.env\\\\swap.vhdx\nmemory=8GB\n";

/** Fake WSL host: registry state plus one distro's files and system generations; records every wsl.exe argv. */
function fakeHost({ registered, files = {}, rebuildFails = false, swap = GOOD_SWAP, gitMissing = false, kvm = "rw" }) {
  const h = { registered, files: { ...files }, rebuildFails, calls: [], logs: [], current: "/nix/store/sys-0", profile: "/nix/store/sys-0" };
  const sh = (argv, opts) => {
    const [cmd, ...a] = argv;
    if (cmd === "sh" && a[1] === 'cat > "$1"') {
      h.files[a[3]] = opts.input;
      return;
    }
    if (cmd === "sh" && a[1].includes("/proc/meminfo")) return MEASURED;
    if (cmd === "sh" && a[1].includes("/dev/kvm")) return kvm === "absent" ? "absent\n" : "present\n";
    if (cmd === "test" || (cmd === "sudo" && a.includes("/dev/kvm"))) {
      if (kvm !== "rw") throw new Error("test exited with 1");
      return "";
    }
    if (cmd === "cat" && a[0] === "/proc/swaps") return "Filename Type Size Used Priority\n/dev/sdc partition 1 0 -2\n";
    if (cmd === "cat") {
      if (!(a[0] in h.files)) throw new Error(`cat: ${a[0]}: No such file`);
      return h.files[a[0]];
    }
    if (cmd === "bash" && a[1].includes("nixos-rebuild")) {
      if (h.rebuildFails) throw new Error("nixos-rebuild boot failed");
      const config = h.files["/etc/nixos/configuration.nix"];
      h.profile = `/nix/store/${createHash("sha256").update(config).digest("hex").slice(0, 8)}`;
      return "";
    }
    if (cmd === "readlink") return `${a[1] === "/run/current-system" ? h.current : h.profile}\n`;
    if (cmd === "id") return "dev\n";
    if (cmd === "nix") return a[0] === "--version" ? "nix (Nix) 2.35.6\n" : "flakes nix-command\n";
    if (cmd === "git") {
      if (gitMissing) throw new Error("env: 'git': No such file or directory");
      return "git version 2.51.0\n";
    }
    if (["true", "test", "sudo"].includes(cmd)) return "";
    throw new Error(`unexpected command ${argv.join(" ")}`);
  };
  h.wsl = (argv, opts = {}) => {
    h.calls.push(argv);
    if (argv[0] === "--import") {
      h.registered = true;
      h.files = { "/etc/nixos/configuration.nix": IMAGE_CONFIG };
      return "";
    }
    if (argv[0] === "--list") {
      if (!h.registered) throw new Error("Windows Subsystem for Linux has no installed distributions.");
      return "  NAME     STATE      VERSION\n* elyos    Stopped    2\n";
    }
    if (argv[0] === "--terminate") {
      h.current = h.profile;
      return "";
    }
    assert.equal(argv[0], "-d");
    return sh(argv.slice(argv.indexOf("-e") + 3), opts);
  };
  h.deps = (dirs, fs = realFs, wslMemory = null) => ({
    wslMemory,
    wsl: h.wsl,
    distros: () => (h.registered ? [{ DistributionName: "elyos", BasePath: DISTRO_DIR }] : []),
    download: async () => "E:\\cache\\nixos.wsl",
    swapState: () => swap,
    log: (msg) => h.logs.push(msg),
    wslConfig: { file: path.join(dirs.home, ".wslconfig"), backup: path.join(dirs.env, "wslconfig.bak"), fs },
    name: "elyos",
    user: "dev",
    distroDir: DISTRO_DIR,
    swapFile: SWAP,
    stateVersion: "26.11",
  });
  return h;
}

/** Fresh home (stands in for %USERPROFILE%) and env (E:\ELYOS\.env) directories under the project cache. */
async function withDirs(fn) {
  const root = path.join(cacheDir, `test-${randomUUID()}`);
  const dirs = { home: path.join(root, "home"), env: path.join(root, "env") };
  realFs.mkdirSync(dirs.home, { recursive: true });
  realFs.mkdirSync(dirs.env, { recursive: true });
  try {
    return await fn(dirs);
  } finally {
    realFs.rmSync(root, { recursive: true, force: true });
  }
}

const runSetup = (h) => withDirs((dirs) => S.setupEnv(h.deps(dirs)));
const wantedConfig = () => S.configurationNix("dev", "26.11");

function assertConverged(h) {
  assert.deepEqual(h.files, { "/etc/nixos/configuration.nix": wantedConfig() });
  assert.notEqual(h.profile, "/nix/store/sys-0");
  assert.equal(h.current, h.profile);
}

test("re-run completes after an interruption between import and writing configuration.nix", async () => {
  const h = fakeHost({ registered: true, files: { "/etc/nixos/configuration.nix": IMAGE_CONFIG } });
  await runSetup(h);
  assertConverged(h);
});

test("re-run completes after an interruption between writing configuration.nix and nixos-rebuild", async () => {
  const h = fakeHost({ registered: true, files: { "/etc/nixos/configuration.nix": wantedConfig() } });
  await runSetup(h);
  assertConverged(h);
});

test("a failed rebuild keeps the running generation; re-run after the fix completes", async () => {
  const h = fakeHost({ registered: true, files: { "/etc/nixos/configuration.nix": '{ networking.hostName = "hand-edited"; }\n' }, rebuildFails: true });
  await assert.rejects(runSetup(h), /nixos-rebuild/);
  assert.equal(h.current, "/nix/store/sys-0");
  assert.equal(h.profile, "/nix/store/sys-0");
  h.rebuildFails = false;
  await runSetup(h);
  assertConverged(h);
});

test("setup fails when the distro has no git, which nix needs to write flake.lock in a git flake", async () => {
  await assert.rejects(runSetup(fakeHost({ registered: true, gitMissing: true })), /git/);
});

test("a host with no WSL distro at all reaches the import", async () => {
  const h = fakeHost({ registered: false });
  await runSetup(h);
  assert.ok(h.calls.some((c) => c[0] === "--import"));
  assertConverged(h);
  const noLxss = (_cmd, args) => (!args.includes("/s") ? "HKEY_CURRENT_USER\\Software\\Microsoft\\Windows\\CurrentVersion\\Run\r\n" : assert.fail("queried Lxss"));
  assert.deepEqual(lxssDistros(noLxss), []);
});

test("a distro without /dev/kvm completes setup and logs the missing KVM as 资源缺失; VM checks cannot run there", async () => {
  const h = fakeHost({ registered: true, kvm: "absent" });
  await runSetup(h);
  assertConverged(h);
  assert.ok(h.logs.some((m) => m.startsWith("资源缺失: /dev/kvm")), h.logs.join("\n"));
  assert.ok(!h.calls.some((c) => c.includes("test")));
});

test("a /dev/kvm that dev or nixbld1 cannot read and write fails setup", async () => {
  await assert.rejects(runSetup(fakeHost({ registered: true, kvm: "no-access" })), /test exited/);
});

test("setup never calls wsl --shutdown, whatever the state", async () => {
  const swaps = [GOOD_SWAP, { ...GOOD_SWAP, fileBusy: false }, { ...GOOD_SWAP, activeSwaps: 0 }, { ...GOOD_SWAP, defaultBusy: ["C:\\t\\swap.vhdx"] }];
  for (const registered of [false, true])
    for (const rebuildFails of [false, true])
      for (const swap of swaps) {
        const h = fakeHost({ registered, files: { "/etc/nixos/configuration.nix": IMAGE_CONFIG }, rebuildFails, swap });
        await runSetup(h).catch(() => {});
        assert.ok(!h.calls.flat().includes("--shutdown"), JSON.stringify({ registered, rebuildFails, swap }));
      }
});

test("swap check fails, naming the reason, unless exactly the configured file is in use", () => {
  const cases = [
    [{ ...GOOD_SWAP, activeSwaps: 2 }, /2 active swap devices/],
    [{ ...GOOD_SWAP, activeSwaps: 0 }, /0 active swap devices/],
    [{ ...GOOD_SWAP, fileExists: false }, /does not exist/],
    [{ ...GOOD_SWAP, fileBusy: false }, /not held open/],
    [{ ...GOOD_SWAP, defaultBusy: ["C:\\Temp\\x\\swap.vhdx"] }, /default swap file: C:\\Temp\\x\\swap\.vhdx/],
  ];
  for (const [state, reason] of cases) {
    assert.throws(() => S.assertSwapInUse(SWAP, state), reason);
    assert.throws(() => S.assertSwapInUse(SWAP, state), /wsl --shutdown" yourself/);
  }
  S.assertSwapInUse(SWAP, GOOD_SWAP);
});

test("writing .wslconfig creates no other file in the user's directory", async () => {
  await withDirs(async (dirs) => {
    const file = path.join(dirs.home, ".wslconfig");
    realFs.writeFileSync(file, ORIGINAL_WSLCONFIG);
    const touched = [];
    const spyFs = { ...realFs };
    for (const fn of ["writeFileSync", "renameSync", "copyFileSync", "appendFileSync", "mkdirSync", "openSync"]) {
      const original = spyFs[fn];
      spyFs[fn] = (p, ...rest) => {
        touched.push(path.resolve(String(p)));
        return original(p, ...rest);
      };
    }
    await S.setupEnv(fakeHost({ registered: true }).deps(dirs, spyFs));
    assert.deepEqual([...new Set(touched.filter((p) => p.startsWith(dirs.home)))], [file]);
    assert.deepEqual(realFs.readdirSync(dirs.home), [".wslconfig"]);
    assert.deepEqual(realFs.readdirSync(dirs.env), []);
    assert.equal(realFs.readFileSync(file, "utf8"), EXPECTED_WSLCONFIG);
  });
});

test("--wsl-memory is the only argument; without it setup-env takes no memory value", () => {
  assert.deepEqual(S.parseSetupArgs([]), { wslMemory: null });
  assert.deepEqual(S.parseSetupArgs(["--wsl-memory", "7GB"]), { wslMemory: "7GB" });
  assert.deepEqual(S.parseSetupArgs(["--wsl-memory", "6144MB"]), { wslMemory: "6144MB" });
  assert.throws(() => S.parseSetupArgs(["--wsl-memory"]), /--wsl-memory needs a value/);
  assert.throws(() => S.parseSetupArgs(["--wsl-memory", "7"]), /like 7GB or 6144MB/);
  assert.throws(() => S.parseSetupArgs(["--wsl-memory", "7GB", "--wsl-memory", "6GB"]), /more than once/);
  assert.throws(() => S.parseSetupArgs(["--memory", "7GB"]), /unknown argument --memory/);
});

test("with --wsl-memory setup writes [wsl2] memory= next to swapFile; without it the memory line stays as it was", async () => {
  await withDirs(async (dirs) => {
    const file = path.join(dirs.home, ".wslconfig");
    realFs.writeFileSync(file, ORIGINAL_WSLCONFIG);
    await S.setupEnv(fakeHost({ registered: true }).deps(dirs, realFs, "7GB"));
    assert.equal(realFs.readFileSync(file, "utf8"), EXPECTED_WSLCONFIG.replace("memory=8GB", "memory=7GB"));
  });
});

test("setup logs the distro's measured MemTotal, SwapTotal and processor count", async () => {
  const h = fakeHost({ registered: true });
  await runSetup(h);
  assert.ok(h.logs.includes("measured in elyos: MemTotal 7097916 kB, SwapTotal 8388608 kB, nproc 2"), h.logs.join("\n"));
});

test("an interrupted backup write never leaves a partial backup; the next run continues with .wslconfig intact", async () => {
  await withDirs(async (dirs) => {
    const file = path.join(dirs.home, ".wslconfig");
    realFs.writeFileSync(file, ORIGINAL_WSLCONFIG);
    const killedFs = {
      ...realFs,
      writeFileSync: (p, d) => {
        if (!p.startsWith(dirs.env)) return realFs.writeFileSync(p, d);
        realFs.writeFileSync(p, String(d).slice(0, 5));
        assert.fail("killed");
      },
    };
    await assert.rejects(S.setupEnv(fakeHost({ registered: true }).deps(dirs, killedFs)), /killed/);
    assert.ok(!realFs.existsSync(path.join(dirs.env, "wslconfig.bak")), "a partial backup must never carry the final name");
    assert.equal(realFs.readFileSync(file, "utf8"), ORIGINAL_WSLCONFIG);

    await S.setupEnv(fakeHost({ registered: true }).deps(dirs));
    assert.equal(realFs.readFileSync(file, "utf8"), EXPECTED_WSLCONFIG);
    assert.deepEqual(realFs.readdirSync(dirs.env), []);
  });
});

test("a .wslconfig write killed after the backup is complete is restored, then redone, on the next run", async () => {
  await withDirs(async (dirs) => {
    const file = path.join(dirs.home, ".wslconfig");
    realFs.writeFileSync(file, ORIGINAL_WSLCONFIG);
    const killedFs = {
      ...realFs,
      writeFileSync: (p, d) => {
        if (p !== file) return realFs.writeFileSync(p, d);
        realFs.writeFileSync(p, "[ws");
        assert.fail("killed");
      },
      rmSync: () => {},
    };
    await assert.rejects(S.setupEnv(fakeHost({ registered: true }).deps(dirs, killedFs)), /killed/);
    await S.setupEnv(fakeHost({ registered: true }).deps(dirs));
    assert.equal(realFs.readFileSync(file, "utf8"), EXPECTED_WSLCONFIG);
    assert.deepEqual(realFs.readdirSync(dirs.env), []);
  });
});

test("a .wslconfig write that reads back differently is rolled back and reported", async () => {
  await withDirs(async (dirs) => {
    const file = path.join(dirs.home, ".wslconfig");
    realFs.writeFileSync(file, ORIGINAL_WSLCONFIG);
    let faults = 1;
    const shortFs = { ...realFs, writeFileSync: (p, d) => realFs.writeFileSync(p, p === file && faults-- > 0 ? String(d).slice(0, 3) : d) };
    await assert.rejects(S.setupEnv(fakeHost({ registered: true }).deps(dirs, shortFs)), /reads back differently/);
    assert.equal(realFs.readFileSync(file, "utf8"), ORIGINAL_WSLCONFIG);
    assert.deepEqual(realFs.readdirSync(dirs.env), []);
  });
});

test("a .wslconfig changed elsewhere while setup runs is left as is and reported; a re-run then updates it", async () => {
  await withDirs(async (dirs) => {
    const file = path.join(dirs.home, ".wslconfig");
    const changedElsewhere = "[wsl2]\nmemory=16GB\n";
    realFs.writeFileSync(file, ORIGINAL_WSLCONFIG);
    let reads = 0;
    const racingFs = {
      ...realFs,
      readFileSync: (p, ...rest) => {
        const text = realFs.readFileSync(p, ...rest);
        if (p === file && reads++ === 0) realFs.writeFileSync(file, changedElsewhere);
        return text;
      },
    };
    await assert.rejects(S.setupEnv(fakeHost({ registered: true }).deps(dirs, racingFs)), /changed by something else.*re-run/);
    assert.equal(realFs.readFileSync(file, "utf8"), changedElsewhere);
    assert.deepEqual(realFs.readdirSync(dirs.env), []);

    await S.setupEnv(fakeHost({ registered: true }).deps(dirs));
    assert.equal(realFs.readFileSync(file, "utf8"), "[wsl2]\nswapFile=E:\\\\ELYOS\\\\.env\\\\swap.vhdx\nmemory=16GB\n");
    assert.deepEqual(realFs.readdirSync(dirs.env), []);
  });
});

test("the configured swap file is not counted as a busy default swap file when %TEMP% contains it", async () => {
  await withDirs(async (dirs) => {
    const configured = path.join(dirs.env, "swap.vhdx");
    const stray = path.join(dirs.home, "swap.vhdx");
    realFs.writeFileSync(configured, "");
    realFs.writeFileSync(stray, "");
    const vars = ["TEMP", "TMP", "TMPDIR"];
    const saved = vars.map((v) => process.env[v]);
    for (const v of vars) process.env[v] = path.dirname(dirs.env);
    try {
      assert.deepEqual(W.defaultSwapFiles(configured), [stray]);
    } finally {
      for (const [i, v] of vars.entries()) {
        if (saved[i] === undefined) delete process.env[v];
        else process.env[v] = saved[i];
      }
    }
  });
});

test("a second concurrent setup is refused instead of importing twice", async () => {
  const name = `elyos-test-${randomUUID()}`;
  let release;
  const first = withLock(name, () => new Promise((r) => (release = r)));
  await assert.rejects(withLock(name, async () => "second"), /already running/);
  release();
  await first;
  assert.equal(await withLock(name, async () => "third"), "third");
});
