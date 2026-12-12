// The control center's resource readings (shell/modules/control-center/resources.mjs): checked here because verify's node-test runs tools/lib/*.test.mjs.
import assert from "node:assert/strict";
import { test } from "node:test";
import { cpuPercent, cpuSample, memoryPercent, storagePercent } from "../../shell/modules/control-center/resources.mjs";

const stat = (user, idle) => `cpu  ${user} 0 10 ${idle} 5 0 0 0 7 0\ncpu0 1 2 3 4 5 6 7 8 9 10\nintr 1\n`;

test("the cpu share is the busy jiffies over all jiffies between two samples, idle and iowait not busy", () => {
  const first = cpuSample(stat(100, 800));
  assert.deepEqual(first, { busy: 110, total: 915 });
  assert.equal(cpuPercent(first, cpuSample(stat(150, 850))), 50);
  assert.equal(cpuPercent(first, cpuSample(stat(100, 900))), 0);
});

test("a /proc/stat without a readable aggregate line, or samples that do not advance, are errors", () => {
  assert.throws(() => cpuSample("cpu0 1 2 3 4 5 6 7 8\n"));
  assert.throws(() => cpuSample("cpu  1 2 x 4 5 6 7 8\n"));
  assert.throws(() => cpuSample("cpu  1 2 3\n"));
  const sample = cpuSample(stat(1, 1));
  assert.throws(() => cpuPercent(sample, sample));
});

test("memory in use is what is not available, over the total", () => {
  assert.equal(memoryPercent("MemTotal:        1000 kB\nMemFree:          100 kB\nMemAvailable:     250 kB\n"), 75);
  assert.throws(() => memoryPercent("MemTotal:        1000 kB\n"));
  assert.throws(() => memoryPercent("MemTotal:        0 kB\nMemAvailable:     0 kB\n"));
});

test("storage in use is df's used over used and available", () => {
  const df = "Filesystem     1024-blocks    Used Available Capacity Mounted on\n/dev/vda         1000000  300000    100000      75% /\n";
  assert.equal(storagePercent(df), 75);
  assert.throws(() => storagePercent("Filesystem 1024-blocks Used Available Capacity Mounted on\n"));
  assert.throws(() => storagePercent("Filesystem 1024-blocks Used Available Capacity Mounted on\n/dev/vda 1 x y 1% /\n"));
});
