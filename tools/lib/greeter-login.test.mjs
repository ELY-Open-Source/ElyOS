// The greeter's login flow (greeter/login.mjs) against a model of greetd 0.10.3 (greetd/src/context.rs, server.rs, greetd_ipc codec) at the byte level.
import assert from "node:assert/strict";
import { test } from "node:test";
import { ALREADY_CONFIGURING, MAX_REPLY_BYTES, MAX_REQUEST_BYTES, encode, faded, frames, initial, retrying, step, waiting } from "../../greeter/login.mjs";

const USER = "ely";
const SESSION = ["/run/current-system/sw/bin/ely-session"];
const PASSWORD = "pw-right-密码";
const WRONG = "pw-wrong-x";
const ANSWER = "pw-second-🔑";
const START_FAILURE = "ely-test: the session did not start";

/** A fixed-seed generator: next(n) is an integer in [0, n). */
function generator(seed) {
  let state = seed;
  return (n) => {
    state = (state * 1103515245 + 12345) % 2147483648;
    return Math.floor((state / 2147483648) * n);
  };
}

const CHARACTERS = ["a", "Z", "0", " ", '"', "\\", "\n", "\u0000", "\u007f", "é", "ß", "密", "码", "😀", "🔑", " "];

function text(next, length) {
  let result = "";
  while (result.length < length) result += CHARACTERS[next(CHARACTERS.length)];
  return result;
}

/** What Quickshell's Socket.write sends for a string: QString::toUtf8. */
const written = (string) => Buffer.from(string, "utf8");

/** How greetd reads one request (greetd_ipc codec: u32 native order, x86_64 and aarch64 little-endian; then serde_json). */
function greetdReads(bytes) {
  const length = bytes.readUInt32LE(0);
  assert.equal(length, bytes.length - 4, "the length prefix covers exactly the body");
  return JSON.parse(bytes.subarray(4).toString("utf8"));
}

/** How greetd writes one reply. */
function greetdWrites(reply) {
  const body = Buffer.from(JSON.stringify(reply), "utf8");
  const prefix = Buffer.alloc(4);
  prefix.writeUInt32LE(body.length);
  return Buffer.concat([prefix, body]);
}

test("every request encodes to what greetd reads back as the same JSON, with each byte of its length prefix below 0x80", () => {
  const next = generator(7);
  for (let round = 0; round < 3000; round++) {
    const kind = next(4);
    const value = text(next, next(3) === 0 ? 1 + next(400) : next(40));
    const request = [
      { type: "create_session", username: value },
      { type: "post_auth_message_response", response: value },
      { type: "post_auth_message_response", response: null },
      { type: "start_session", cmd: [value, text(next, next(10))], env: [] },
    ][kind];
    const encoded = encode(request);
    const bytes = written(encoded);
    for (let i = 0; i < 4; i++) assert.ok(encoded.charCodeAt(i) < 0x80, `prefix character ${i} of ${JSON.stringify(encoded.slice(0, 4))}`);
    assert.deepEqual(greetdReads(bytes), request);
    assert.ok(bytes.length - 4 - Buffer.byteLength(JSON.stringify(request)) <= 0x80, "at most 128 bytes of padding");
  }
});

test("bodies whose unpadded length has a byte at or above 0x80 are padded past it, up to MAX_REQUEST_BYTES", () => {
  for (let length = 100; length < 1200; length++) {
    const request = { type: "post_auth_message_response", response: "x".repeat(length) };
    const bytes = written(encode(request));
    assert.deepEqual(greetdReads(bytes), request);
    assert.equal(bytes.readUInt32LE(0) & 0x80808080, 0);
  }
  const body = (n) => ({ type: "post_auth_message_response", response: "x".repeat(n - JSON.stringify({ type: "post_auth_message_response", response: "" }).length) });
  assert.equal(written(encode(body(MAX_REQUEST_BYTES))).length, MAX_REQUEST_BYTES + 4);
  assert.throws(() => encode(body(MAX_REQUEST_BYTES + 1)), /over/);
});

test("a string that is not valid Unicode is refused instead of being dropped by JSON.stringify", () => {
  assert.throws(() => encode({ type: "post_auth_message_response", response: "a\ud800b" }), URIError);
  assert.throws(() => encode({ type: "start_session", cmd: ["\udc00"], env: [] }), URIError);
});

test("frames reads greetd's replies from any split of the bytes into reads, keeping only the offset past whole ones", () => {
  const next = generator(11);
  for (let round = 0; round < 500; round++) {
    const replies = Array.from({ length: 1 + next(6) }, () =>
      [
        { type: "success" },
        { type: "error", error_type: next(2) === 0 ? "auth_error" : "error", description: text(next, next(300)) },
        { type: "auth_message", auth_message_type: ["visible", "secret", "info", "error"][next(4)], auth_message: text(next, next(200)) },
      ][next(3)],
    );
    const all = Buffer.concat(replies.map(greetdWrites));
    const read = [];
    let received = 0;
    let offset = 0;
    while (received < all.length) {
      received = Math.min(all.length, received + 1 + next(60));
      const result = frames(all.subarray(0, received), offset);
      read.push(...result.replies);
      offset = result.offset;
    }
    assert.deepEqual(read, replies);
    assert.equal(offset, all.length);
  }
});

test("frames refuses a length over MAX_REPLY_BYTES, bytes that are not UTF-8, JSON that does not parse and JSON that is not a greetd response", () => {
  const prefixed = (body) => Buffer.concat([Buffer.from([body.length & 0xff, (body.length >> 8) & 0xff, 0, 0]), body]);
  const long = Buffer.alloc(4);
  long.writeUInt32LE(MAX_REPLY_BYTES + 1);
  assert.throws(() => frames(long, 0), /over/);
  assert.throws(() => frames(prefixed(Buffer.from([0x7b, 0xff, 0x7d])), 0), URIError);
  assert.throws(() => frames(prefixed(Buffer.from("{\"type\":")), 0), SyntaxError);
  for (const value of [null, 3, [], { type: "hello" }, { type: "error", error_type: "auth_error" }, { type: "auth_message", auth_message_type: "loud", auth_message: "" }])
    assert.throws(() => frames(prefixed(Buffer.from(JSON.stringify(value))), 0), /not a greetd response/);
});

/** greetd's one context, shared by every connection: the session being configured and the scheduled one. */
class Greetd {
  constructor(options = {}) {
    this.up = options.up ?? true;
    this.questions = options.questions ?? [{ kind: "secret", text: "Password:" }];
    this.startFailures = options.startFailures ?? 0;
    this.alreadyOnce = options.alreadyOnce ?? false;
    this.configuring = null;
    this.scheduled = null;
    this.requests = [];
  }

  connect() {
    return this.up ? { inbox: Buffer.alloc(0), outbox: [], open: true } : null;
  }

  receive(connection, bytes) {
    connection.inbox = Buffer.concat([connection.inbox, bytes]);
    while (connection.inbox.length >= 4 && connection.inbox.length - 4 >= connection.inbox.readUInt32LE(0)) {
      const length = connection.inbox.readUInt32LE(0);
      const request = greetdReads(connection.inbox.subarray(0, 4 + length));
      connection.inbox = connection.inbox.subarray(4 + length);
      this.requests.push(request);
      connection.outbox.push(greetdWrites(this.handle(request, connection)));
    }
  }

  question() {
    const session = this.configuring;
    if (session.script.length === 0) return { type: "success" };
    return { type: "auth_message", auth_message_type: session.script[0].kind, auth_message: session.script[0].text };
  }

  handle(request, connection) {
    const error = (description) => ({ type: "error", error_type: "error", description });
    switch (request.type) {
      case "create_session":
        if (this.alreadyOnce) {
          this.alreadyOnce = false;
          return error(ALREADY_CONFIGURING);
        }
        if (this.configuring !== null) return error(ALREADY_CONFIGURING);
        if (this.scheduled !== null) return error("a session is already scheduled");
        this.configuring = { user: request.username, script: this.questions.map((q) => ({ ...q })), first: true, failed: false, owner: connection };
        return this.question();
      case "post_auth_message_response": {
        const session = this.configuring;
        if (session === null) return error("no session under configuration");
        if (session.failed) return error("session failed");
        if (session.script.length === 0) return error("session has no pending questions");
        const head = session.script.shift();
        if (head.kind === "info" || head.kind === "error") {
          assert.equal(request.response, null, "a message that needs no answer is acknowledged without one");
          return this.question();
        }
        const expected = session.first ? PASSWORD : head.answer;
        session.first = false;
        if (request.response !== expected) {
          session.failed = true;
          return { type: "error", error_type: "auth_error", description: "pam_authenticate: AUTH_ERR" };
        }
        return this.question();
      }
      case "start_session": {
        const session = this.configuring;
        this.configuring = null;
        if (session === null) return error("no session under configuration");
        if (session.failed || session.script.length > 0) return error("session is not ready");
        if (this.startFailures > 0) {
          this.startFailures -= 1;
          return error(START_FAILURE);
        }
        this.scheduled = request.cmd;
        return { type: "success" };
      }
      case "cancel_session": {
        // context.rs takes the session before cancelling it; a session whose authentication failed has no worker left to tell.
        const session = this.configuring;
        this.configuring = null;
        if (session?.failed) return error("unable to send message: Connection refused (os error 111)");
        return { type: "success" };
      }
      default:
        throw new Error(`greetd model: unknown request ${request.type}`);
    }
  }
}

/** Login.qml around step(): the socket, the password between submit and greetd's first question, and the field. */
class Greeter {
  constructor(greetd, available = true) {
    this.greetd = greetd;
    this.state = initial(available);
    this.trail = [this.state.ui];
    this.connection = null;
    this.connecting = false;
    this.closingConnection = null;
    this.bytes = Buffer.alloc(0);
    this.offset = 0;
    this.pending = "";
    this.typed = "";
    this.field = "";
    this.logs = [];
    this.sent = [];
    this.shakes = 0;
    this.remembered = false;
    this.quit = false;
    this.lastEvent = null;
    this.dispatch({ type: "start" });
  }

  get ui() {
    return this.state.ui;
  }

  dispatch(event) {
    this.lastEvent = event.type;
    const result = step(this.state, event);
    this.state = result.state;
    if (this.trail[this.trail.length - 1] !== this.state.ui) this.trail.push(this.state.ui);
    for (const effect of result.effects) this.run(effect);
    if (this.state.attempt === null) this.pending = "";
  }

  request(purpose) {
    switch (purpose) {
      case "cancel":
      case "cleanup":
      case "rebuild":
        return { type: "cancel_session" };
      case "create":
        return { type: "create_session", username: USER };
      case "answer":
        return { type: "post_auth_message_response", response: this.pending };
      case "ack":
        return { type: "post_auth_message_response", response: null };
      case "respond":
        return { type: "post_auth_message_response", response: this.typed };
      case "start":
        return { type: "start_session", cmd: SESSION, env: [] };
      default:
        throw new Error(`unknown purpose ${purpose}`);
    }
  }

  run(effect) {
    if (effect.log !== undefined) {
      this.logs.push(effect.log);
    } else if (effect.send !== undefined) {
      assert.ok(this.connection?.open, `${effect.send} written with no open connection`);
      const request = this.request(effect.send);
      this.sent.push({ purpose: effect.send, request, ui: this.state.ui, event: this.lastEvent });
      this.greetd.receive(this.connection, written(encode(request)));
    } else if (effect === "connect") {
      assert.ok(!this.connecting && this.connection === null && this.closingConnection === null, "connect while a connection is in use");
      this.connecting = true;
    } else if (effect === "disconnect") {
      assert.ok(this.connection !== null, "disconnect with no connection");
      this.connection.open = false;
      this.closingConnection = this.connection;
      this.connection = null;
    } else if (effect === "clear") {
      this.field = "";
    } else if (effect === "shake") {
      this.shakes += 1;
    } else if (effect === "remember") {
      this.remembered = true;
    } else if (effect === "quit") {
      this.quit = true;
    } else {
      throw new Error(`unknown effect ${JSON.stringify(effect)}`);
    }
  }

  // The field's text on Enter, as Login.submit does.
  submit(value) {
    if (value === "") return;
    this.typed = value;
    if (this.state.ui === "submit") this.pending = value;
    this.dispatch({ type: "submit" });
    this.typed = "";
  }

  // The socket connects, or fails to.
  settleConnect() {
    this.connecting = false;
    const connection = this.greetd.connect();
    if (connection === null) {
      this.dispatch({ type: "closed" });
      return;
    }
    this.connection = connection;
    this.bytes = Buffer.alloc(0);
    this.offset = 0;
    this.dispatch({ type: "connected" });
  }

  // The socket reports the end of a connection the greeter closed.
  settleClose() {
    this.closingConnection = null;
    this.dispatch({ type: "closed" });
  }

  // greetd's end of the connection goes away.
  drop() {
    this.connection.open = false;
    this.connection = null;
    this.dispatch({ type: "closed" });
  }

  // One read from the socket: everything greetd has written so far, or only its next reply.
  deliver(all = true) {
    const connection = this.connection;
    const chunks = all ? connection.outbox.splice(0) : connection.outbox.splice(0, 1);
    this.bytes = Buffer.concat([this.bytes, ...chunks]);
    let result;
    try {
      result = frames(this.bytes, this.offset);
    } catch (error) {
      this.dispatch({ type: "malformed", detail: error.message });
      return;
    }
    this.offset = result.offset;
    for (const reply of result.replies) {
      if (this.connection !== connection) break;
      this.dispatch({ type: "reply", reply });
    }
  }

  // Runs connections, replies and closes until nothing is left to happen without the user, the timers or the fades.
  pump() {
    for (let guard = 0; guard < 100; guard++) {
      if (this.connecting) this.settleConnect();
      else if (this.closingConnection !== null) this.settleClose();
      else if (this.connection !== null && this.connection.outbox.length > 0) this.deliver();
      else return;
    }
    throw new Error("pump did not settle");
  }

  purposes() {
    return this.sent.map((entry) => entry.purpose);
  }
}

test("a wrong password fails with greeter.error.auth_failed, empties the field, shakes, cancels greetd's failed session and closes the connection", () => {
  const greetd = new Greetd();
  const greeter = new Greeter(greetd);
  greeter.pump();
  assert.equal(greeter.state.link, "closed", "the startup check's connection is closed once greetd confirmed it has no session");
  greeter.field = WRONG;
  greeter.submit(WRONG);
  assert.equal(greeter.ui, "verifying");
  greeter.pump();
  assert.equal(greeter.ui, "submit");
  assert.equal(greeter.state.hint, "greeter.error.auth_failed");
  assert.equal(greeter.field, "");
  assert.equal(greeter.shakes, 1);
  assert.deepEqual(greeter.purposes(), ["cancel", "cancel", "create", "answer", "cleanup"]);
  assert.equal(greetd.configuring, null);
  assert.equal(greeter.state.link, "closed");
  assert.deepEqual(greeter.trail, ["submit", "verifying", "submit"]);
});

test("the right password fades out, starts the session only once faded, then remembers the user and quits", () => {
  const greetd = new Greetd();
  const greeter = new Greeter(greetd);
  greeter.pump();
  greeter.submit(PASSWORD);
  greeter.pump();
  assert.equal(greeter.ui, "fading");
  assert.ok(!greeter.purposes().includes("start"));
  greeter.dispatch({ type: "fadedOut" });
  greeter.pump();
  assert.equal(greeter.ui, "done");
  assert.deepEqual(greetd.scheduled, SESSION);
  assert.ok(greeter.remembered && greeter.quit);
  assert.deepEqual(greeter.trail, ["submit", "verifying", "fading", "launching", "done"]);
});

test("a submit while the startup check is still connecting waits for it, then goes out behind its cancel_session", () => {
  const greetd = new Greetd();
  greetd.configuring = { user: "left", script: [], first: false, failed: false, owner: null };
  const greeter = new Greeter(greetd);
  greeter.submit(PASSWORD);
  assert.equal(greeter.ui, "verifying");
  greeter.pump();
  assert.deepEqual(greeter.purposes(), ["cancel", "create", "answer"]);
  assert.equal(greeter.ui, "fading");
});

test("no GREETD_SOCK: unreachable from the start, never connecting", () => {
  const greeter = new Greeter(new Greetd(), false);
  assert.equal(greeter.ui, "unreachable");
  assert.equal(greeter.state.reason, "unavailable");
  assert.equal(retrying(greeter.state), false);
  greeter.dispatch({ type: "retry" });
  greeter.submit(PASSWORD);
  assert.equal(greeter.connecting, false);
  assert.equal(greeter.ui, "unreachable");
});

test("greetd not listening: unreachable at startup; once it listens, a retry's cancel_session reply reopens submit", () => {
  const greetd = new Greetd({ up: false });
  const greeter = new Greeter(greetd);
  greeter.pump();
  assert.equal(greeter.ui, "unreachable");
  assert.equal(greeter.state.reason, "unavailable");
  assert.ok(retrying(greeter.state));
  greeter.dispatch({ type: "retry" });
  greeter.pump();
  assert.equal(greeter.ui, "unreachable");
  greetd.up = true;
  greeter.dispatch({ type: "retry" });
  greeter.settleConnect();
  assert.equal(greeter.ui, "unreachable", "connected is not enough: greetd must answer the cancel_session first");
  greeter.pump();
  assert.equal(greeter.ui, "submit");
});

test("a submit that finds greetd gone ends unreachable", () => {
  const greetd = new Greetd();
  const greeter = new Greeter(greetd);
  greeter.pump();
  greetd.up = false;
  greeter.submit(PASSWORD);
  greeter.pump();
  assert.equal(greeter.ui, "unreachable");
  assert.equal(greeter.state.reason, "unavailable");
});

test("the authentication connection ending mid-attempt is unreachable at once; reconnecting cancels the orphaned session before submit reopens, and the next login works", () => {
  const greetd = new Greetd();
  const greeter = new Greeter(greetd);
  greeter.pump();
  greeter.submit(PASSWORD);
  greeter.settleConnect();
  assert.notEqual(greetd.configuring, null);
  greeter.drop();
  assert.equal(greeter.ui, "unreachable");
  assert.equal(greeter.state.reason, "disconnected");
  assert.notEqual(greetd.configuring, null, "greetd keeps a session whose connection ended");
  greeter.dispatch({ type: "retry" });
  greeter.pump();
  assert.equal(greeter.ui, "submit");
  assert.equal(greetd.configuring, null);
  greeter.submit(PASSWORD);
  greeter.pump();
  assert.equal(greeter.ui, "fading");
});

test("a failed session start fades back in before submit reopens with greeter.error.session_failed and greetd's description; submit is refused while fading back", () => {
  const greetd = new Greetd({ startFailures: 1 });
  const greeter = new Greeter(greetd);
  greeter.pump();
  greeter.submit(PASSWORD);
  greeter.pump();
  greeter.dispatch({ type: "fadedOut" });
  greeter.pump();
  assert.equal(greeter.ui, "returning");
  assert.equal(greeter.state.hint, "greeter.error.session_failed");
  assert.equal(greeter.state.detail, START_FAILURE);
  const before = greeter.sent.length;
  greeter.submit(PASSWORD);
  assert.equal(greeter.ui, "returning");
  assert.equal(greeter.sent.length, before);
  assert.equal(greeter.connecting, false);
  greeter.dispatch({ type: "fadedIn" });
  assert.equal(greeter.ui, "submit");
  greeter.submit(PASSWORD);
  greeter.pump();
  greeter.dispatch({ type: "fadedOut" });
  greeter.pump();
  assert.equal(greeter.ui, "done");
  assert.deepEqual(greeter.trail, ["submit", "verifying", "fading", "launching", "returning", "submit", "verifying", "fading", "launching", "done"]);
});

test("a session greetd still configures is rebuilt under verifying with the one password, and the right password starts the session", () => {
  const greetd = new Greetd({ alreadyOnce: true });
  const greeter = new Greeter(greetd);
  greeter.pump();
  greeter.field = PASSWORD;
  greeter.submit(PASSWORD);
  greeter.pump();
  assert.deepEqual(greeter.purposes(), ["cancel", "cancel", "create", "rebuild", "create", "answer"]);
  assert.equal(greeter.field, PASSWORD, "the field is not emptied");
  greeter.dispatch({ type: "fadedOut" });
  greeter.pump();
  assert.equal(greeter.ui, "done");
  assert.deepEqual(greetd.scheduled, SESSION);
  assert.deepEqual(greeter.trail, ["submit", "verifying", "fading", "launching", "done"]);
});

test("a rebuilt session with a wrong password fails like any other", () => {
  const greetd = new Greetd({ alreadyOnce: true });
  const greeter = new Greeter(greetd);
  greeter.pump();
  greeter.submit(WRONG);
  greeter.pump();
  assert.equal(greeter.ui, "submit");
  assert.equal(greeter.state.hint, "greeter.error.auth_failed");
  assert.deepEqual(greeter.trail, ["submit", "verifying", "submit"]);
});

test("no result within the timeout is unreachable without cancelling; a late failure reopens submit and a late success logs in", () => {
  for (const password of [WRONG, PASSWORD]) {
    const greetd = new Greetd();
    const greeter = new Greeter(greetd);
    greeter.pump();
    greeter.submit(password);
    greeter.settleConnect();
    greeter.deliver(false);
    greeter.deliver(false);
    assert.ok(waiting(greeter.state));
    greeter.dispatch({ type: "timeout" });
    assert.equal(greeter.ui, "unreachable");
    assert.equal(greeter.state.reason, "timeout");
    assert.equal(retrying(greeter.state), false, "the attempt is still in progress");
    assert.ok(!greeter.purposes().includes("cleanup"));
    greeter.pump();
    if (password === WRONG) {
      assert.equal(greeter.ui, "submit");
      assert.equal(greeter.state.hint, "greeter.error.auth_failed");
    } else {
      assert.equal(greeter.ui, "fading");
      greeter.dispatch({ type: "fadedOut" });
      greeter.pump();
      assert.equal(greeter.ui, "done");
    }
  }
});

test("a session start with no reply within the timeout is unreachable; its late result is still taken", () => {
  for (const failures of [0, 1]) {
    const greetd = new Greetd({ startFailures: failures });
    const greeter = new Greeter(greetd);
    greeter.pump();
    greeter.submit(PASSWORD);
    greeter.pump();
    greeter.dispatch({ type: "fadedOut" });
    greeter.dispatch({ type: "timeout" });
    assert.equal(greeter.ui, "unreachable");
    assert.ok(!faded(greeter.ui));
    greeter.pump();
    assert.equal(greeter.ui, failures === 0 ? "done" : "submit");
  }
});

test("a second question asks for a response that goes to the same authentication; messages that need no answer are logged and acknowledged", () => {
  const greetd = new Greetd({
    questions: [
      { kind: "info", text: "Welcome" },
      { kind: "secret", text: "Password:" },
      { kind: "error", text: "Your password expires soon" },
      { kind: "visible", text: "Token:", answer: ANSWER },
    ],
  });
  const greeter = new Greeter(greetd);
  greeter.pump();
  greeter.field = PASSWORD;
  greeter.submit(PASSWORD);
  greeter.pump();
  assert.equal(greeter.ui, "respond");
  assert.equal(greeter.field, "");
  assert.deepEqual(greeter.purposes(), ["cancel", "cancel", "create", "ack", "answer", "ack"]);
  assert.ok(greeter.logs.includes("greetd info: Welcome") && greeter.logs.includes("greetd error: Your password expires soon"));
  greeter.submit(ANSWER);
  assert.equal(greeter.ui, "verifying");
  greeter.pump();
  assert.equal(greeter.ui, "fading");
});

test("bytes that are not a greetd reply, and a cancel_session greetd does not answer in time, close the connection as unreachable; a retry recovers", () => {
  const greetd = new Greetd();
  const greeter = new Greeter(greetd);
  greeter.pump();
  greeter.submit(PASSWORD);
  greeter.settleConnect();
  greeter.connection.outbox.unshift(Buffer.from([0xff, 0xff, 0xff, 0x7f]));
  greeter.deliver();
  assert.equal(greeter.ui, "unreachable");
  assert.equal(greeter.state.reason, "protocol");
  greeter.pump();
  greeter.dispatch({ type: "retry" });
  greeter.settleConnect();
  assert.ok(waiting(greeter.state), "the cancel_session reply is waited for with the timeout");
  greeter.dispatch({ type: "timeout" });
  assert.equal(greeter.state.reason, "timeout");
  greeter.pump();
  greeter.dispatch({ type: "retry" });
  greeter.pump();
  assert.equal(greeter.ui, "submit");
});

test("random runs keep the flow's promises", () => {
  const reached = new Set();
  for (let seed = 1; seed <= 3000; seed++) {
    const next = generator(seed);
    const greetd = new Greetd({
      up: next(5) !== 0,
      startFailures: next(3),
      alreadyOnce: next(4) === 0,
      questions: [
        [{ kind: "secret", text: "Password:" }],
        [{ kind: "info", text: "Hello" }, { kind: "secret", text: "Password:" }],
        [{ kind: "secret", text: "Password:" }, { kind: "visible", text: "Token:", answer: ANSWER }],
        [],
      ][next(4)],
    });
    const greeter = new Greeter(greetd);
    const submitted = [];
    const check = () => {
      reached.add(greeter.ui);
      assert.notEqual(greeter.state.reason, "protocol", `seed ${seed}: greetd's replies were taken for a protocol error: ${greeter.logs.join("; ")}`);
      for (const log of greeter.logs) for (const secret of [PASSWORD, WRONG, ANSWER]) assert.ok(!log.includes(secret), `seed ${seed}: a password in the log: ${log}`);
    };
    for (let round = 0; round < 60 && !greeter.quit; round++) {
      const before = greeter.ui;
      const choices = [];
      if (greeter.connecting) choices.push(() => greeter.settleConnect());
      if (greeter.closingConnection !== null) choices.push(() => greeter.settleClose());
      if (greeter.connection !== null && greeter.connection.outbox.length > 0) choices.push(() => greeter.deliver(next(2) === 0));
      if (greeter.connection !== null && next(8) === 0) choices.push(() => greeter.drop());
      choices.push(() => {
        greetd.up = !greetd.up;
      });
      choices.push(() => {
        const value = [PASSWORD, WRONG, ANSWER][next(3)];
        submitted.push({ value, ui: greeter.ui });
        greeter.submit(value);
      });
      if (greeter.ui === "fading") choices.push(() => greeter.dispatch({ type: "fadedOut" }));
      if (greeter.ui === "returning") choices.push(() => greeter.dispatch({ type: "fadedIn" }));
      if (waiting(greeter.state)) choices.push(() => greeter.dispatch({ type: "timeout" }));
      if (retrying(greeter.state)) choices.push(() => greeter.dispatch({ type: "retry" }));
      const sentBefore = greeter.sent.length;
      choices[next(choices.length)]();
      check();
      for (const entry of greeter.sent.slice(sentBefore)) {
        if (entry.purpose === "start") assert.ok(entry.ui === "launching" && entry.event === "fadedOut", `seed ${seed}: start_session outside the end of the fade-out`);
        if (entry.purpose === "answer") assert.equal(entry.request.response, submitted.filter((s) => s.ui === "submit").at(-1).value, `seed ${seed}: the answer is not the password submitted`);
        if (entry.purpose === "respond") assert.equal(entry.request.response, submitted.at(-1).value, `seed ${seed}: a response that is not the field's text`);
      }
      if (greeter.ui === "submit" && before !== "submit") {
        const leftover = greetd.configuring;
        assert.ok(leftover === null || leftover.failed || leftover.owner !== greeter.connection || greeter.state.sent.includes("cleanup"), `seed ${seed}: submit while greetd still authenticates this greeter's session`);
      }
    }
    // With greetd up, the fades ending and the timers firing, every run ends where the user can act, or in the session.
    greetd.up = true;
    for (let guard = 0; guard < 50 && !greeter.quit; guard++) {
      greeter.pump();
      if (greeter.ui === "fading") greeter.dispatch({ type: "fadedOut" });
      else if (greeter.ui === "returning") greeter.dispatch({ type: "fadedIn" });
      else if (retrying(greeter.state)) greeter.dispatch({ type: "retry" });
      else if (waiting(greeter.state) && !greeter.connecting && (greeter.connection === null || greeter.connection.outbox.length === 0)) greeter.dispatch({ type: "timeout" });
      else if (greeter.ui === "unreachable" && greeter.connection !== null) greeter.drop();
      else break;
      check();
    }
    assert.ok(["submit", "respond", "done"].includes(greeter.ui), `seed ${seed}: stuck in ${greeter.ui} (${greeter.state.reason}); trail ${greeter.trail.join(" ")}`);
  }
  assert.deepEqual([...reached].sort(), ["done", "fading", "launching", "respond", "returning", "submit", "unreachable", "verifying"]);
});
