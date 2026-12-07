import assert from "node:assert/strict";
import { createHash, randomUUID } from "node:crypto";
import * as realFs from "node:fs";
import path from "node:path";
import { test } from "node:test";
import { withLock } from "./env.mjs";
import { cacheDir } from "./paths.mjs";
import { assertSwapInUse, ENTRY, ENTRY_NIX, ENV_NIX, envNix, setupEnv } from "./setup.mjs";
import { lxssDistros } from "./wsl.mjs";
import { recoverWslConfig, writeWslConfig } from "./wslconfig.mjs";

const DISTRO_DIR = "E:\\ELYOS\\.env\\wsl";
const SWAP = "E:\\ELYOS\\.env\\swap.vhdx";
const GOOD_SWAP = { activeSwaps: 1, fileExists: true, fileBusy: true, defaultBusy: [] };
const IMAGE_CONFIG = '{ ... }: { imports = [ <nixos-wsl/modules> ]; wsl.defaultUser = "nixos"; }\n';

function tempDir() {
  const dir = path.join(cacheDir, `test-${randomUUID()}`);
  realFs.mkdirSync(dir, { recursive: true });
  return dir;
}

/** Fake WSL host: a registry of distros and one distro's files, recording every wsl.exe argv. */
function fakeHost({ registered, files = {}, rebuildFails = false, swap = GOOD_SWAP }) {
  const h = { registered, files: { ...files }, calls: [], current: "/nix/store/sys-0", profile: "/nix/store/sys-0" };
  const sh = (argv, opts) => {
    const [cmd, ...a] = argv;
    const f = h.files;
    if (cmd === "sh" && a[1] === 'cat "$1" 2>/dev/null || true') return f[a[3]] ?? "";
    if (cmd === "sh" && a[1] === 'cat > "$1"') return void (f[a[3]] = opts.input);
    if (cmd === "cat" && a[0] === "/proc/swaps") return "Filename Type Size Used Priority\n/dev/sdc partition 1 0 -2\n";
    if (cmd === "cat") {
      if (!(a[0] in f)) throw new Error(`cat: ${a[0]}: No such file`);
      return f[a[0]];
    }
    if (cmd === "rm") {
      for (const k of Object.keys(f)) if (k === a[1] || k.startsWith(`${a[1]}/`)) delete f[k];
      return "";
    }
    if (cmd === "cp") {
      for (const k of Object.keys(f)) if (k.startsWith(`${a[1]}/`)) f[a[2] + k.slice(a[1].length)] = f[k];
      return "";
    }
    if (cmd === "mv") {
      f[a[1]] = f[a[0]];
      delete f[a[0]];
      return "";
    }
    if (cmd === "bash" && a[1].includes("nixos-rebuild")) {
      if (rebuildFails) throw new Error("nixos-rebuild boot failed");
      const entry = a[3] ?? ENTRY_NIX;
      const env = f[path.posix.join(path.posix.dirname(entry), "elyos-env.nix")] ?? "";
      h.profile = `/nix/store/${createHash("sha256").update(f[entry] + env).digest("hex").slice(0, 8)}`;
      return "";
    }
    if (cmd === "readlink") return `${a[1] === "/run/current-system" ? h.current : h.profile}\n`;
    if (cmd === "id") return "dev\n";
    if (cmd === "nix") return a[0] === "--version" ? "nix (Nix) 2.35.6\n" : "flakes nix-command\n";
    if (["true", "test", "sudo"].includes(cmd)) return "";
    throw new Error(`unexpected command ${argv.join(" ")}`);
  };
  h.wsl = (argv, opts = {}) => {
    h.calls.push(argv);
    if (argv[0] === "--import") {
      h.registered = true;
      h.files = { [ENTRY_NIX]: IMAGE_CONFIG };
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
    const e = argv.indexOf("-e");
    return sh(argv.slice(e + 3), opts);
  };
  h.deps = (home, env) => ({
    wsl: h.wsl,
    distros: () => (h.registered ? [{ DistributionName: "elyos", BasePath: DISTRO_DIR }] : []),
    download: async () => "E:\\cache\\nixos.wsl",
    swapState: () => swap,
    log: () => {},
    wslConfig: { file: path.join(home, ".wslconfig"), backup: path.join(env, "wslconfig.bak"), fs: realFs },
    name: "elyos",
    user: "dev",
    distroDir: DISTRO_DIR,
    swapFile: SWAP,
    stateVersion: "26.11",
  });
  return h;
}

async function runSetup(h) {
  const root = tempDir();
  const [home, env] = [path.join(root, "home"), path.join(root, "env")];
  realFs.mkdirSync(home);
  realFs.mkdirSync(env);
  try {
    await setupEnv(h.deps(home, env));
  } finally {
    realFs.rmSync(root, { recursive: true, force: true });
  }
}

const USER_ENTRY = '{ ... }:\n{\n  imports = [ ./elyos-env.nix ];\n  networking.hostName = "mine";\n}\n';

test("successful rebuild keeps the user's settings in configuration.nix and replaces elyos-env.nix", async () => {
  const h = fakeHost({ registered: true, files: { [ENTRY_NIX]: USER_ENTRY, [ENV_NIX]: "# old\n" } });
  await runSetup(h);
  assert.deepEqual(h.files, { [ENTRY_NIX]: USER_ENTRY, [ENV_NIX]: envNix("dev", "26.11") });
});

test("failed rebuild keeps both configuration.nix and elyos-env.nix", async () => {
  const files = { [ENTRY_NIX]: USER_ENTRY, [ENV_NIX]: "# old\n" };
  const h = fakeHost({ registered: true, files, rebuildFails: true });
  await assert.rejects(runSetup(h), /nixos-rebuild/);
  assert.deepEqual(h.files, files);
});

test("re-run fails with the line to add when configuration.nix no longer imports elyos-env.nix", async () => {
  const files = { [ENTRY_NIX]: '{ ... }: { networking.hostName = "mine"; }\n', [ENV_NIX]: "# old\n" };
  const h = fakeHost({ registered: true, files });
  await assert.rejects(runSetup(h), /imports = \[ \.\/elyos-env\.nix \];/);
  assert.deepEqual(h.files, files);
});

test("a host with no WSL distro at all reaches the import and gets the entry configuration", async () => {
  const h = fakeHost({ registered: false });
  await runSetup(h);
  assert.ok(h.calls.some((c) => c[0] === "--import"));
  assert.deepEqual(h.files, { [ENTRY_NIX]: ENTRY, [ENV_NIX]: envNix("dev", "26.11") });
  const noLxss = (cmd, args) => (!args.includes("/s") ? "HKEY_CURRENT_USER\\Software\\Microsoft\\Windows\\CurrentVersion\\Run\r\n" : assert.fail("queried Lxss"));
  assert.deepEqual(lxssDistros(noLxss), []);
});

test("setup never calls wsl --shutdown, whatever the state", async () => {
  const swaps = [GOOD_SWAP, { ...GOOD_SWAP, fileBusy: false }, { ...GOOD_SWAP, activeSwaps: 0 }, { ...GOOD_SWAP, defaultBusy: ["C:\\t\\swap.vhdx"] }];
  for (const registered of [false, true])
    for (const rebuildFails of [false, true])
      for (const swap of swaps) {
        const h = fakeHost({ registered, files: { [ENTRY_NIX]: USER_ENTRY }, rebuildFails, swap });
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
    assert.throws(() => assertSwapInUse(SWAP, state), reason);
    assert.throws(() => assertSwapInUse(SWAP, state), /wsl --shutdown" yourself/);
  }
  assertSwapInUse(SWAP, GOOD_SWAP);
});

test("writing .wslconfig creates no other file in the user's directory", async () => {
  const h = fakeHost({ registered: true, files: { [ENTRY_NIX]: USER_ENTRY } });
  const root = tempDir();
  const [home, env] = [path.join(root, "home"), path.join(root, "env")];
  realFs.mkdirSync(home);
  realFs.mkdirSync(env);
  const touched = [];
  const spyFs = { ...realFs };
  for (const fn of ["writeFileSync", "renameSync", "copyFileSync", "appendFileSync", "mkdirSync"]) {
    spyFs[fn] = (p, ...rest) => (touched.push(path.resolve(String(p))), realFs[fn](p, ...rest));
  }
  try {
    realFs.writeFileSync(path.join(home, ".wslconfig"), "[wsl2]\nmemory=8GB\n");
    const deps = h.deps(home, env);
    await setupEnv({ ...deps, wslConfig: { ...deps.wslConfig, fs: spyFs } });
    const file = path.join(home, ".wslconfig");
    assert.deepEqual(touched.filter((p) => p.startsWith(home)), [file]);
    assert.deepEqual(realFs.readdirSync(home), [".wslconfig"]);
    assert.deepEqual(realFs.readdirSync(env), []);
    assert.equal(realFs.readFileSync(file, "utf8"), "[wsl2]\nswapFile=E:\\\\ELYOS\\\\.env\\\\swap.vhdx\nmemory=8GB\n");
  } finally {
    realFs.rmSync(root, { recursive: true, force: true });
  }
});

test("a failed or interrupted .wslconfig write is rolled back from the backup", () => {
  const root = tempDir();
  const file = path.join(root, ".wslconfig");
  const backup = path.join(root, "wslconfig.bak");
  try {
    realFs.writeFileSync(file, "[wsl2]\nmemory=8GB\n");
    let faults = 1;
    const tornFs = { ...realFs, writeFileSync: (p, d) => (p === file && faults-- > 0 ? (realFs.writeFileSync(p, String(d).slice(0, 3)), assert.fail("disk full")) : realFs.writeFileSync(p, d)) };
    assert.throws(() => writeWslConfig({ file, backup, text: "[wsl2]\nswapFile=x\n", fs: tornFs }), /disk full/);
    assert.equal(realFs.readFileSync(file, "utf8"), "[wsl2]\nmemory=8GB\n");
    assert.ok(!realFs.existsSync(backup));

    faults = 1;
    const shortFs = { ...realFs, writeFileSync: (p, d) => realFs.writeFileSync(p, p === file && faults-- > 0 ? String(d).slice(0, 3) : d) };
    assert.throws(() => writeWslConfig({ file, backup, text: "[wsl2]\nswapFile=x\n", fs: shortFs }), /reads back differently/);
    assert.equal(realFs.readFileSync(file, "utf8"), "[wsl2]\nmemory=8GB\n");

    realFs.writeFileSync(backup, JSON.stringify({ existed: true, content: "[wsl2]\nmemory=8GB\n" }));
    realFs.writeFileSync(file, "[ws");
    assert.equal(recoverWslConfig({ file, backup }), true);
    assert.equal(realFs.readFileSync(file, "utf8"), "[wsl2]\nmemory=8GB\n");
    assert.ok(!realFs.existsSync(backup));

    realFs.writeFileSync(backup, JSON.stringify({ existed: false, content: "" }));
    assert.equal(recoverWslConfig({ file, backup }), true);
    assert.ok(!realFs.existsSync(file));
  } finally {
    realFs.rmSync(root, { recursive: true, force: true });
  }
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
