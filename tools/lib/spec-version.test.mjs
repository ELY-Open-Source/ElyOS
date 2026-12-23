// The version a spec in docs/ states in its header against its version table (TASKS.md T79b).
import assert from "node:assert/strict";
import { readdirSync, readFileSync } from "node:fs";
import { test } from "node:test";

const docs = new URL("../../docs/", import.meta.url);
const tableHead = /^\|\s*规范版本\s*\|/;
const specs = readdirSync(docs)
  .filter((name) => name.endsWith(".md"))
  .map((name) => ({ name, lines: readFileSync(new URL(name, docs), "utf8").split(/\r?\n/) }))
  .filter(({ lines }) => lines.some((line) => /^规范版本/.test(line) || tableHead.test(line)));

test("each spec's header states the last version of its version table, whose rows count up from 1", () => {
  assert.notEqual(specs.length, 0);
  for (const { name, lines } of specs) {
    const header = Number(lines.map((line) => line.match(/^规范版本\s*(\d+)/)?.[1]).find(Boolean));
    assert.ok(header > 0, `docs/${name}: no version in the header`);
    const head = lines.findIndex((line) => tableHead.test(line));
    assert.notEqual(head, -1, `docs/${name}: no version table`);
    const rows = lines.slice(head + 2);
    const end = rows.findIndex((line) => !line.startsWith("|"));
    const versions = rows.slice(0, end === -1 ? rows.length : end).map((row) => row.split("|")[1].trim());
    assert.deepEqual(versions, Array.from({ length: header }, (_, i) => String(i + 1)), `docs/${name}: the header says version ${header}`);
  }
});
