// Client for the QEMU guest agent on a unix socket: newline-delimited JSON requests, one reply per request.
import net from "node:net";
import { pollUntil } from "./poll.mjs";

/** Splits received text into complete JSON lines; returns [parsed messages, unparsed rest]. */
export function splitMessages(buffer) {
  const lines = buffer.split("\n");
  const rest = lines.pop();
  return [lines.filter((line) => line.trim()).map((line) => JSON.parse(line)), rest];
}

/** The base64 out-data/err-data of a guest-exec-status reply, decoded. */
export function decodeExecStatus(status) {
  const text = (data) => (data === undefined ? "" : Buffer.from(data, "base64").toString("utf8"));
  return { exited: status.exited, code: status.exitcode, signal: status.signal, stdout: text(status["out-data"]), stderr: text(status["err-data"]) };
}

export class GuestAgent {
  #socket;
  #buffer = "";
  #waiters = [];
  #queue = [];
  #closed = null;
  #nextId = Math.floor(Math.random() * 1e9);

  constructor(socket) {
    this.#socket = socket;
    socket.setEncoding("utf8");
    socket.on("data", (chunk) => {
      const [messages, rest] = splitMessages(this.#buffer + chunk);
      this.#buffer = rest;
      for (const message of messages) {
        const waiter = this.#waiters.shift();
        if (waiter) waiter.resolve(message);
        else this.#queue.push(message);
      }
    });
    socket.on("close", () => {
      this.#closed = new Error("guest agent socket closed");
      for (const waiter of this.#waiters.splice(0)) waiter.reject(this.#closed);
    });
    socket.on("error", (error) => {
      this.#closed = error;
      for (const waiter of this.#waiters.splice(0)) waiter.reject(error);
    });
  }

  /** The error that made the channel unusable (closed, failed, or a reply went missing); null while it works. */
  get broken() {
    return this.#closed;
  }

  static connect(path) {
    return new Promise((resolve, reject) => {
      const socket = net.connect(path);
      socket.once("connect", () => resolve(new GuestAgent(socket)));
      socket.once("error", reject);
    });
  }

  #next(timeoutMs) {
    if (this.#queue.length) return Promise.resolve(this.#queue.shift());
    if (this.#closed) return Promise.reject(this.#closed);
    return new Promise((resolve, reject) => {
      const waiter = { resolve, reject };
      const timer = setTimeout(() => {
        this.#waiters.splice(this.#waiters.indexOf(waiter), 1);
        resolve(null);
      }, timeoutMs);
      waiter.resolve = (message) => {
        clearTimeout(timer);
        resolve(message);
      };
      waiter.reject = (error) => {
        clearTimeout(timer);
        reject(error);
      };
      this.#waiters.push(waiter);
    });
  }

  /** Waits until the agent in the guest answers a guest-sync; earlier unanswered requests' replies are discarded. */
  async sync(timeoutMs, signal) {
    await pollUntil(
      async () => {
        const id = ++this.#nextId;
        this.#socket.write(`${JSON.stringify({ execute: "guest-sync", arguments: { id } })}\n`);
        for (;;) {
          const message = await this.#next(1000);
          if (message === null) return false;
          if (message.return === id) return true;
        }
      },
      { timeoutMs, intervalMs: 0, what: "the guest agent to answer", signal },
    );
  }

  /** Sends a command the agent does not answer, such as guest-shutdown. */
  send(execute) {
    this.#socket.write(`${JSON.stringify({ execute })}\n`);
  }

  /** Sends one command after sync; throws on an error reply. Replies carry no id, so after a missed reply every later request fails. */
  async request(execute, args, timeoutMs = 30000) {
    if (this.#closed) throw this.#closed;
    this.#socket.write(`${JSON.stringify(args === undefined ? { execute } : { execute, arguments: args })}\n`);
    const message = await this.#next(timeoutMs);
    if (message === null) {
      this.#closed = new Error(`guest agent did not answer ${execute} within ${timeoutMs} ms; later replies cannot be matched to requests`);
      throw this.#closed;
    }
    if (message.error) throw new Error(`guest agent ${execute}: ${message.error.class}: ${message.error.desc}`);
    return message.return;
  }

  /** Runs argv in the guest as root and returns {code, signal, stdout, stderr} once it exits. */
  async exec(argv, { timeoutMs = 30000, intervalMs = 20, signal } = {}) {
    const { pid } = await this.request("guest-exec", { path: argv[0], arg: argv.slice(1), "capture-output": true });
    let status;
    await pollUntil(
      async () => {
        status = decodeExecStatus(await this.request("guest-exec-status", { pid }));
        return status.exited;
      },
      { timeoutMs, intervalMs, what: `${argv.join(" ")} to exit in the guest`, signal },
    );
    return status;
  }

  close() {
    this.#socket.end();
  }
}
