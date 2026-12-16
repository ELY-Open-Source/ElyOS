// The launcher's app unit names (shell/modules/launcher/unit.mjs) against the grammar elyd parses (docs/elyd.md section 2).
import assert from "node:assert/strict";
import { test } from "node:test";
import { appUnit, systemdEscape } from "../../shell/modules/launcher/unit.mjs";

const GRAMMAR = /^app-ely-((?:[A-Za-z0-9:_.]|\\x[0-9a-f]{2})+)-[0-9a-f]{8}\.service$/;
const SUFFIXES = [0, 1, 0xffff, 0x10000000, 0xffffffff];
const PIECES = ["a", "Z", "0", ":", "_", ".", "-", " ", "/", "\\", "é", "启", "😀", "\u0001"];

/** A deterministic generator, so a failure names the ID that caused it. */
function random(seed) {
  let state = seed;
  return () => {
    state = (state + 0x6d2b79f5) >>> 0;
    let t = Math.imul(state ^ (state >>> 15), 1 | state);
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
    return ((t ^ (t >>> 14)) >>> 0) / 0x100000000;
  };
}

function ids(count) {
  const next = random(47);
  return Array.from({ length: count }, () => {
    const length = 1 + Math.floor(next() * 260);
    return Array.from({ length }, () => PIECES[Math.floor(next() * PIECES.length)]).join("");
  });
}

function systemdUnescape(escaped) {
  const bytes = [];
  for (let i = 0; i < escaped.length; i++) {
    if (escaped[i] === "\\") {
      bytes.push(parseInt(escaped.slice(i + 2, i + 4), 16));
      i += 3;
    } else bytes.push(escaped.charCodeAt(i));
  }
  return new TextDecoder("utf-8", { fatal: true }).decode(Uint8Array.from(bytes));
}

test("whether an ID gets a unit name depends on the ID alone, never on the suffix", () => {
  for (const id of ids(2000)) {
    const named = SUFFIXES.map((suffix) => appUnit(id, suffix) !== "");
    assert.ok(named.every((n) => n === named[0]), JSON.stringify(id));
  }
});

test("a named unit is at most 255 bytes, follows the grammar and gives back its ID", () => {
  for (const id of ids(2000)) {
    for (const suffix of SUFFIXES) {
      const unit = appUnit(id, suffix);
      if (unit === "") continue;
      assert.ok(Buffer.byteLength(unit) <= 255, unit);
      const match = GRAMMAR.exec(unit);
      assert.ok(match, unit);
      assert.equal(systemdUnescape(match[1]), id);
      assert.ok(!match[1].startsWith("."), unit);
    }
  }
});

test("an ID is named up to 230 escaped bytes and not one byte more", () => {
  assert.equal(appUnit("a".repeat(230), 0xffffffff).length, 255);
  assert.equal(appUnit("a".repeat(231), 0), "");
  assert.equal(systemdEscape("启".repeat(19)).length, 228);
  assert.notEqual(appUnit("启".repeat(19), 0), "");
  assert.equal(appUnit("启".repeat(20), 0), "");
});

test("escape keeps only systemd-escape's plain characters and a non-leading dot", () => {
  assert.equal(systemdEscape("org.example.App-1"), "org.example.App\\x2d1");
  assert.equal(systemdEscape(".hidden"), "\\x2ehidden");
  assert.equal(systemdEscape("a b/c"), "a\\x20b\\x2fc");
  assert.equal(systemdEscape("é"), "\\xc3\\xa9");
});
