import assert from "node:assert/strict";
import { mkdirSync, rmSync } from "node:fs";
import net from "node:net";
import path from "node:path";
import { test } from "node:test";
import { fileURLToPath } from "node:url";
import { decodeExecStatus, GuestAgent, splitMessages } from "./qga.mjs";

test("splitMessages parses complete lines and keeps the unfinished rest", () => {
  assert.deepEqual(splitMessages('{"return":1}\n\n{"return":{}}\n{"ret'), [[{ return: 1 }, { return: {} }], '{"ret']);
});

test("decodeExecStatus decodes base64 output and keeps exit details", () => {
  const status = { exited: true, exitcode: 3, "out-data": Buffer.from("hi\n").toString("base64") };
  assert.deepEqual(decodeExecStatus(status), { exited: true, code: 3, signal: undefined, stdout: "hi\n", stderr: "" });
});

/** A fake guest agent on a socket in the project's .cache/ (a named pipe on Windows); handle maps a request to a reply or undefined. */
async function withAgent(handle, body) {
  const repo = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..", "..");
  const name = `qga-test-${process.pid}`;
  const cache = path.join(repo, ".cache");
  const address = process.platform === "win32" ? `\\\\.\\pipe\\${name}` : path.join(cache, `${name}.sock`);
  if (process.platform !== "win32") {
    mkdirSync(cache, { recursive: true });
    rmSync(address, { force: true });
  }
  const sockets = [];
  const server = net.createServer((socket) => {
    sockets.push(socket);
    let buffer = "";
    socket.setEncoding("utf8");
    socket.on("data", (chunk) => {
      const [requests, rest] = splitMessages(buffer + chunk);
      buffer = rest;
      for (const request of requests) {
        const reply = handle(request);
        if (reply !== undefined) socket.write(`${JSON.stringify(reply)}\n`);
      }
    });
  });
  await new Promise((resolve) => server.listen(address, resolve));
  const agent = await GuestAgent.connect(address);
  try {
    await body(agent);
  } finally {
    agent.close();
    for (const socket of sockets) socket.destroy();
    await new Promise((resolve) => server.close(resolve));
  }
}

test("sync skips stale replies until its own id comes back", async () => {
  let syncs = 0;
  await withAgent(
    (request) => {
      if (request.execute === "guest-sync") {
        syncs++;
        return syncs === 1 ? { return: request.arguments.id - 1 } : { return: request.arguments.id };
      }
      return { return: { version: "test" } };
    },
    async (agent) => {
      await agent.sync(5000);
      assert.equal(syncs, 2);
      assert.deepEqual(await agent.request("guest-info"), { version: "test" });
    },
  );
});

test("exec runs guest-exec, polls guest-exec-status until exited, and decodes the output", async () => {
  let polls = 0;
  await withAgent(
    (request) => {
      if (request.execute === "guest-exec") {
        assert.deepEqual(request.arguments, { path: "/bin/echo", arg: ["hi"], "capture-output": true });
        return { return: { pid: 42 } };
      }
      if (request.execute === "guest-exec-status") {
        assert.deepEqual(request.arguments, { pid: 42 });
        polls++;
        return { return: polls < 3 ? { exited: false } : { exited: true, exitcode: 0, "out-data": Buffer.from("hi\n").toString("base64") } };
      }
    },
    async (agent) => {
      const result = await agent.exec(["/bin/echo", "hi"], { intervalMs: 1 });
      assert.deepEqual(result, { exited: true, code: 0, signal: undefined, stdout: "hi\n", stderr: "" });
      assert.equal(polls, 3);
    },
  );
});

test("an error reply is thrown with its class and description", async () => {
  await withAgent(
    () => ({ error: { class: "GenericError", desc: "no such pid" } }),
    async (agent) => {
      await assert.rejects(agent.request("guest-exec-status", { pid: 1 }), { message: "guest agent guest-exec-status: GenericError: no such pid" });
    },
  );
});

test("after a reply goes missing every later request fails instead of taking the wrong reply", async () => {
  let answered = false;
  await withAgent(
    () => {
      if (answered) return { return: "late" };
      answered = true;
      return undefined;
    },
    async (agent) => {
      await assert.rejects(agent.request("guest-info", undefined, 50), /did not answer guest-info within 50 ms/);
      await assert.rejects(agent.request("guest-info"), /later replies cannot be matched/);
    },
  );
});

test("broken is null while the channel works and the error once a reply went missing", async () => {
  let answered = false;
  await withAgent(
    () => {
      if (answered) return { return: {} };
      answered = true;
      return undefined;
    },
    async (agent) => {
      assert.equal(agent.broken, null);
      await assert.rejects(agent.request("guest-info", undefined, 50));
      assert.match(agent.broken.message, /later replies cannot be matched/);
    },
  );
});
