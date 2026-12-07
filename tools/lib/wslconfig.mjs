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

/** .wslconfig path values use doubled backslashes. */
export const encodeWslPath = (p) => p.replaceAll("\\", "\\\\");
export const decodeWslPath = (v) => v.replace(/^"(.*)"$/, "$1").replaceAll("\\\\", "\\");
