// Client for QEMU's machine protocol (QMP) on a unix socket: a greeting, qmp_capabilities, then one reply per numbered command; events are dropped.
import net from "node:net";
import { splitMessages } from "./qga.mjs";

export class Qmp {
  #socket;
  #buffer = "";
  #pending = new Map();
  #greeting;
  #closed = null;
  #nextId = 0;

  constructor(socket) {
    this.#socket = socket;
    this.#greeting = Promise.withResolvers();
    socket.setEncoding("utf8");
    socket.on("data", (chunk) => {
      const [messages, rest] = splitMessages(this.#buffer + chunk);
      this.#buffer = rest;
      for (const message of messages) this.#receive(message);
    });
    const fail = (error) => {
      this.#closed ??= error;
      this.#greeting.reject(this.#closed);
      for (const waiter of this.#pending.values()) waiter.reject(this.#closed);
      this.#pending.clear();
    };
    socket.on("close", () => fail(new Error("QMP socket closed")));
    socket.on("error", fail);
  }

  #receive(message) {
    if (message.QMP) return this.#greeting.resolve(message.QMP);
    if (message.event) return;
    const waiter = this.#pending.get(message.id);
    if (!waiter) {
      this.#closed ??= new Error(`QMP reply without a pending command: ${JSON.stringify(message).slice(0, 200)}`);
      return;
    }
    this.#pending.delete(message.id);
    if (message.error) waiter.reject(new Error(`QMP ${waiter.command}: ${message.error.class}: ${message.error.desc}`));
    else waiter.resolve(message.return);
  }

  /** Connects, waits for the greeting and leaves capabilities negotiation mode. */
  static async connect(path, timeoutMs = 30000) {
    const socket = await new Promise((resolve, reject) => {
      const s = net.connect(path);
      s.once("connect", () => resolve(s));
      s.once("error", reject);
    });
    const qmp = new Qmp(socket);
    const timer = setTimeout(() => socket.destroy(new Error(`no QMP greeting on ${path} within ${timeoutMs} ms`)), timeoutMs);
    try {
      await qmp.#greeting.promise;
    } finally {
      clearTimeout(timer);
    }
    await qmp.execute("qmp_capabilities");
    return qmp;
  }

  /** Runs one command and returns its "return"; rejects on an error reply, a closed socket or after timeoutMs. */
  execute(command, args, timeoutMs = 30000) {
    if (this.#closed) return Promise.reject(this.#closed);
    const id = ++this.#nextId;
    const { promise, resolve, reject } = Promise.withResolvers();
    const timer = setTimeout(() => {
      this.#pending.delete(id);
      reject(new Error(`QMP ${command} got no reply within ${timeoutMs} ms`));
    }, timeoutMs);
    this.#pending.set(id, {
      command,
      resolve: (value) => {
        clearTimeout(timer);
        resolve(value);
      },
      reject: (error) => {
        clearTimeout(timer);
        reject(error);
      },
    });
    this.#socket.write(`${JSON.stringify(args === undefined ? { execute: command, id } : { execute: command, arguments: args, id })}\n`);
    return promise;
  }

  close() {
    this.#socket.end();
  }
}
