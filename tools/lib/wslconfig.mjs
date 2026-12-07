import * as nodeFs from "node:fs";

/** Sets key=value inside [section] of INI text, keeping every other line untouched. */
export function setIniValue(text, section, key, value) {
  const eol = text.includes("\r\n") ? "\r\n" : "\n";
  const lines = text.length ? text.split(/\r?\n/) : [];
  const isHeader = (l) => /^\s*\[.*\]\s*$/.test(l);
  const start = lines.findIndex((l) => l.trim().toLowerCase() === `[${section.toLowerCase()}]`);
  const entry = `${key}=${value}`;
  if (start === -1) {
    while (lines.length && lines.at(-1) === "") lines.pop();
    if (lines.length) lines.push("");
    lines.push(`[${section}]`, entry, "");
    return lines.join(eol);
  }
  let end = lines.findIndex((l, i) => i > start && isHeader(l));
  if (end === -1) end = lines.length;
  const keyRe = new RegExp(`^\\s*${key}\\s*=`, "i");
  const hits = [];
  for (let i = start + 1; i < end; i++) if (keyRe.test(lines[i])) hits.push(i);
  if (hits.length) {
    lines[hits[0]] = entry;
    for (const i of hits.slice(1).reverse()) lines.splice(i, 1);
  } else {
    lines.splice(start + 1, 0, entry);
  }
  return lines.join(eol);
}

/** Reads key from [section]; returns undefined when absent. */
export function getIniValue(text, section, key) {
  let inSection = false;
  for (const raw of text.split(/\r?\n/)) {
    const l = raw.trim();
    if (/^\[.*\]$/.test(l)) inSection = l.toLowerCase() === `[${section.toLowerCase()}]`;
    else if (inSection) {
      const m = new RegExp(`^${key}\\s*=\\s*(.*)$`, "i").exec(l);
      if (m) return m[1].trim();
    }
  }
  return undefined;
}

/**
 * Cleans up after an interrupted write: drops an unfinished backup temp file, and puts file back
 * as recorded in a (always complete) backup, then deletes it. Returns true when a restore happened.
 */
export function recoverWslConfig({ file, backup, fs = nodeFs }) {
  fs.rmSync(`${backup}.tmp`, { force: true });
  if (!fs.existsSync(backup)) return false;
  const saved = JSON.parse(fs.readFileSync(backup, "utf8"));
  if (saved.existed) fs.writeFileSync(file, saved.content);
  else fs.rmSync(file, { force: true });
  fs.rmSync(backup);
  return true;
}

/**
 * Writes text to file in place. If file no longer matches the state text was computed from (existed,
 * before), nothing is written and an error asks for a re-run. Otherwise the old state is saved to backup
 * (outside the file's directory) first, via a temp file renamed on the same drive so backup is never
 * partial; if the write throws or reads back differently, the old state is restored and the error rethrown.
 * A short window between that comparison and the write remains: Node cannot lock the file exclusively on Windows.
 */
export function writeWslConfig({ file, backup, existed, before, text, fs = nodeFs }) {
  const nowExists = fs.existsSync(file);
  if (nowExists !== existed || (nowExists && fs.readFileSync(file, "utf8") !== before)) {
    throw new Error(`${file} was changed by something else while setup-env was running; nothing was written, re-run`);
  }
  fs.writeFileSync(`${backup}.tmp`, JSON.stringify({ existed, content: before }));
  fs.renameSync(`${backup}.tmp`, backup);
  try {
    fs.writeFileSync(file, text);
    const readBack = fs.readFileSync(file, "utf8");
    if (readBack !== text) throw new Error(`${file} reads back differently from what was written`);
  } catch (err) {
    recoverWslConfig({ file, backup, fs });
    throw err;
  }
  fs.rmSync(backup);
}

/** .wslconfig path values use doubled backslashes. */
export const encodeWslPath = (p) => p.replaceAll("\\", "\\\\");
export const decodeWslPath = (v) => v.replace(/^"(.*)"$/, "$1").replaceAll("\\\\", "\\");
