// Unit tests of shell/modules/ai-panel/chat.mjs: what each end of an elyd turn shows in the panel.
import assert from "node:assert/strict";
import { test } from "node:test";
import { fill, outcome, refusal } from "../../shell/modules/ai-panel/chat.mjs";

test("each Failed error of docs/elyd.md section 3 has its panel end", () => {
  assert.deepEqual(outcome("cancelled", "p"), { stopped: true });
  assert.deepEqual(outcome("network", "p"), { error: "ai.error.network", args: { detail: "" } });
  assert.deepEqual(outcome("http 401", "p"), { error: "ai.error.auth", args: { provider: "p" } });
  assert.deepEqual(outcome("http 403", "p"), { error: "ai.error.auth", args: { provider: "p" } });
  assert.deepEqual(outcome("http 500", "p"), { error: "ai.error.http", args: { status: "500" } });
  assert.deepEqual(outcome("http 307", "p"), { error: "ai.error.http", args: { status: "307" } });
  assert.deepEqual(outcome("stream", "p"), { error: "ai.error.interrupted", args: {} });
  assert.deepEqual(outcome("interrupted", "p"), { error: "ai.error.interrupted", args: {} });
  assert.deepEqual(outcome("failed", "p"), { error: "ai.error.failed", args: {} });
});

test("an error elyd does not name is no end the panel knows", () => {
  for (const error of ["", "http", "http 40", "http 4011", "HTTP 401", "cancelled ", "timeout"]) assert.equal(outcome(error, "p"), null, error);
});

test("a refused start shows denied, unavailable, or failed for any other error", () => {
  assert.deepEqual(refusal("Denied"), { error: "ai.error.denied", args: {} });
  assert.deepEqual(refusal("unavailable"), { error: "ai.error.unavailable", args: {} });
  for (const name of ["Invalid", "NotFound", "Failed"]) assert.deepEqual(refusal(name), { error: "ai.error.failed", args: {} }, name);
});

test("fill replaces the slots it has values for and keeps the rest", () => {
  assert.equal(fill("{mode} · {model} {other}", { mode: "本地", model: "m" }), "本地 · m {other}");
});
