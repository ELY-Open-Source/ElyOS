import { createHash } from "node:crypto";
import { createReadStream, createWriteStream, existsSync, renameSync } from "node:fs";
import { mkdir } from "node:fs/promises";
import path from "node:path";
import { Readable } from "node:stream";
import { pipeline } from "node:stream/promises";
import { log } from "./run.mjs";

async function sha256(file) {
  const hash = createHash("sha256");
  await pipeline(createReadStream(file), hash);
  return hash.digest("hex");
}

async function fetchOk(url) {
  const res = await fetch(url);
  if (!res.ok) throw new Error(`GET ${url} failed: HTTP ${res.status}`);
  return res;
}

/** Downloads url into dir (reusing a verified copy) and checks it against the published .sha256. */
export async function downloadVerified(url, dir) {
  await mkdir(dir, { recursive: true });
  const file = path.join(dir, path.basename(new URL(url).pathname));
  const expected = (await (await fetchOk(`${url}.sha256`)).text()).trim().split(/\s+/)[0].toLowerCase();
  if (!/^[0-9a-f]{64}$/.test(expected)) throw new Error(`bad checksum file for ${url}: ${expected}`);
  if (existsSync(file) && (await sha256(file)) === expected) {
    log(`reusing verified download ${file}`);
    return file;
  }
  log(`downloading ${url} -> ${file}`);
  const part = `${file}.part`;
  await pipeline(Readable.fromWeb((await fetchOk(url)).body), createWriteStream(part));
  const actual = await sha256(part);
  if (actual !== expected) throw new Error(`sha256 mismatch for ${url}: expected ${expected}, got ${actual}`);
  renameSync(part, file);
  return file;
}
