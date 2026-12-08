import assert from "node:assert/strict";
import { mkdirSync, rmSync } from "node:fs";
import net from "node:net";
import path from "node:path";
import { test } from "node:test";
import { fileURLToPath } from "node:url";
import { splitMessages } from "./qga.mjs";
import { Qmp } from "./qmp.mjs";

/** A fake QEMU monitor on a socket in the project's .cache/ (a named pipe on Windows); handle maps a command to the messages it sends back. */
async function withMonitor(handle, body) {
  const repo = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..", "..");
  const name = `qmp-test-${process.pid}`;
  const cache = path.join(repo, ".cache");
  const address = process.platform === "win32" ? `\\\\.\\pipe\\${name}` : path.join(cache, `${name}.sock`);
  if (process.platform !== "win32") {
    mkdirSync(cache, { recursive: true });
    rmSync(address, { force: true });
  }
  const seen = [];
  const sockets = [];
  const server = net.createServer((socket) => {
    sockets.push(socket);
    socket.write(`${JSON.stringify({ QMP: { version: { qemu: { major: 10 } }, capabilities: [] } })}\n`);
    let buffer = "";
    socket.setEncoding("utf8");
    socket.on("data", (chunk) => {
      const [requests, rest] = splitMessages(buffer + chunk);
      buffer = rest;
      for (const request of requests) {
        seen.push(request);
        for (const reply of handle(request)) socket.write(`${JSON.stringify(reply)}\n`);
      }
    });
  });
  await new Promise((resolve) => server.listen(address, resolve));
  const qmp = await Qmp.connect(address);
  try {
    await body(qmp, seen);
  } finally {
    qmp.close();
    for (const socket of sockets) socket.destroy();
    await new Promise((resolve) => server.close(resolve));
  }
}

test("QMP negotiates capabilities, skips events and matches replies to commands by id", async () => {
  const handle = (request) => {
    if (request.execute === "query-status") return [{ event: "RESUME", timestamp: {} }, { id: request.id, return: { status: "running" } }];
    return [{ id: request.id, return: {} }];
  };
  await withMonitor(handle, async (qmp, seen) => {
    assert.deepEqual(await qmp.execute("query-status"), { status: "running" });
    assert.deepEqual(seen.map((r) => r.execute), ["qmp_capabilities", "query-status"]);
    assert.deepEqual(seen[1], { execute: "query-status", id: 2 });
  });
});

test("an error reply rejects with QEMU's class and description; a missing reply rejects after the timeout", async () => {
  const handle = (request) => {
    if (request.execute === "screendump") return [{ id: request.id, error: { class: "GenericError", desc: "no surface" } }];
    if (request.execute === "silent") return [];
    return [{ id: request.id, return: {} }];
  };
  await withMonitor(handle, async (qmp) => {
    await assert.rejects(qmp.execute("screendump", { filename: "x.ppm" }), /QMP screendump: GenericError: no surface/);
    await assert.rejects(qmp.execute("silent", undefined, 50), /QMP silent got no reply within 50 ms/);
  });
});
