// The greeter's login flow (greeter/login.mjs) against a model of greetd 0.10.3 (greetd/src/context.rs, server.rs, greetd_ipc codec) at the byte level.
import assert from "node:assert/strict";
import { test } from "node:test";
import {
  ALREADY_CONFIGURING,
  MAX_ANSWER_LENGTH,
  MAX_CONNECTION_BYTES,
  MAX_REPLY_BYTES,
  MAX_REQUEST_BYTES,
  deadlineKey,
  encode,
  frames,
  initial,
  retrying,
  step,
  wire,
} from "../../greeter/login.mjs";
import { utf8 } from "../../shell/modules/ai-panel/utf8.mjs";

const USER = "ely";
const SESSION = ["/run/current-system/sw/bin/ely-session"];
const PASSWORD = "pw-right-密码";
const WRONG = "pw-wrong-x";
const ANSWER = "pw-second-🔑";
const START_FAILURE = "ely-test: the session did not start";
const ALREADY_SCHEDULED = "a session is already scheduled";

/** A fixed-seed generator: next(n) is an integer in [0, n). */
function generator(seed) {
  let state = seed;
  return (n) => {
    state = (state * 1103515245 + 12345) % 2147483648;
    return Math.floor((state / 2147483648) * n);
  };
}

const CHARACTERS = ["a", "Z", "0", " ", '"', "\\", "\n", "\u0000", "\u0001", "\u007f", "é", "ß", "密", "码", "😀", "🔑", " "];

// Valid Unicode of at most length UTF-16 code units, never splitting a surrogate pair.
function text(next, length) {
  let result = "";
  for (;;) {
    const character = CHARACTERS[next(CHARACTERS.length)];
    if (result.length + character.length > length) return result;
    result += character;
  }
}

/** What Quickshell's Socket.write sends for a string: QString::toUtf8. */
const written = (string) => Buffer.from(string, "utf8");

/** How greetd reads one request (greetd_ipc codec: u32 native order, x86_64 and aarch64 little-endian; then serde_json). */
function greetdReads(bytes) {
  const length = bytes.readUInt32LE(0);
  assert.equal(length, bytes.length - 4, "the length prefix covers exactly the body");
  return JSON.parse(bytes.subarray(4).toString("utf8"));
}

const prefixed = (body) => {
  const prefix = Buffer.alloc(4);
  prefix.writeUInt32LE(body.length);
  return Buffer.concat([prefix, body]);
};

/** How greetd writes one reply. */
const greetdWrites = (reply) => prefixed(Buffer.from(JSON.stringify(reply), "utf8"));

const read = (bytes, offset = 0) => frames(bytes, offset, utf8);

test("every request encodes to what greetd reads back as the same JSON, with each byte of its length prefix below 0x80", () => {
  const next = generator(7);
  for (let round = 0; round < 3000; round++) {
    const value = text(next, next(3) === 0 ? 1 + next(400) : next(40));
    const request = [
      { type: "create_session", username: value },
      { type: "post_auth_message_response", response: value },
      { type: "post_auth_message_response", response: null },
      { type: "start_session", cmd: [value, text(next, next(10))], env: [] },
      { type: "cancel_session" },
    ][next(5)];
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

test("any text the password field accepts (MAX_ANSWER_LENGTH code units) encodes in every request it goes into", () => {
  const next = generator(5);
  const worst = ["\u0001".repeat(MAX_ANSWER_LENGTH), "\\".repeat(MAX_ANSWER_LENGTH), "密".repeat(MAX_ANSWER_LENGTH), "😀".repeat(MAX_ANSWER_LENGTH / 2)];
  for (let round = 0; round < 300; round++) worst.push(text(next, MAX_ANSWER_LENGTH - next(3)));
  for (const value of worst) {
    assert.ok(value.length <= MAX_ANSWER_LENGTH);
    for (const request of [
      { type: "post_auth_message_response", response: value },
      { type: "create_session", username: value },
    ])
      assert.deepEqual(greetdReads(written(encode(request))), request);
  }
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
    const got = [];
    let received = 0;
    let offset = 0;
    while (received < all.length) {
      received = Math.min(all.length, received + 1 + next(60));
      const result = read(all.subarray(0, received), offset);
      got.push(...result.replies);
      offset = result.offset;
    }
    assert.deepEqual(got, replies);
    assert.equal(offset, all.length);
  }
});

test("frames refuses a length over MAX_REPLY_BYTES, bytes that are not UTF-8 (an encoded surrogate among them), JSON that does not parse and JSON that is not a greetd response", () => {
  const long = Buffer.alloc(4);
  long.writeUInt32LE(MAX_REPLY_BYTES + 1);
  assert.throws(() => read(long), /over/);
  const message = (bytes) => Buffer.concat([Buffer.from('{"type":"auth_message","auth_message_type":"info","auth_message":"'), Buffer.from(bytes), Buffer.from('"}')]);
  for (const bad of [[0xed, 0xa0, 0x80], [0xed, 0xbf, 0xbf], [0xff], [0xc0, 0x80], [0xe0, 0x80, 0x80], [0xf4, 0x90, 0x80, 0x80], [0xe5, 0xaf]])
    assert.throws(() => read(prefixed(message(bad))), /not UTF-8/, `bytes ${bad.map((b) => b.toString(16)).join(" ")}`);
  assert.deepEqual(read(prefixed(message([0xed, 0x9f, 0xbf]))).replies[0].auth_message, "퟿");
  assert.throws(() => read(prefixed(Buffer.from('{"type":'))), SyntaxError);
  for (const value of [null, 3, [], { type: "hello" }, { type: "error", error_type: "auth_error" }, { type: "auth_message", auth_message_type: "loud", auth_message: "" }])
    assert.throws(() => read(prefixed(Buffer.from(JSON.stringify(value)))), /not a greetd response/);
});

test("frames refuses a connection that has received over MAX_CONNECTION_BYTES in all, though each reply is small", () => {
  const one = greetdWrites({ type: "auth_message", auth_message_type: "info", auth_message: "x".repeat(2000) });
  const count = Math.floor(MAX_CONNECTION_BYTES / one.length);
  const within = Buffer.concat(Array.from({ length: count }, () => one));
  assert.equal(read(within).replies.length, count);
  const over = Buffer.concat([within, one]);
  assert.throws(() => read(over, within.length), /over/);
});

/** greetd's one context, shared by every connection: the session being configured and the scheduled one. */
class Greetd {
  constructor(options = {}) {
    this.up = options.up ?? true;
    this.questions = options.questions ?? [{ kind: "secret", text: "Password:" }];
    this.startFailures = options.startFailures ?? 0;
    // start_session whose reply is lost with the connection: "processed" schedules the session first, "unprocessed" never does,
    // "inflight" does once finishStarts() runs (greetd still awaits the session worker while new connections are served).
    this.lostStarts = options.lostStarts ?? [];
    this.unfinished = [];
    this.alreadyOnce = options.alreadyOnce ?? false;
    this.configuring = null;
    this.scheduled = null;
    this.requests = [];
  }

  connect() {
    return this.up ? { inbox: Buffer.alloc(0), outbox: [], open: true, ended: false, requests: 0 } : null;
  }

  receive(connection, bytes) {
    assert.ok(connection.open, "a request on a closed connection");
    connection.inbox = Buffer.concat([connection.inbox, bytes]);
    while (connection.inbox.length >= 4 && connection.inbox.length - 4 >= connection.inbox.readUInt32LE(0)) {
      const length = connection.inbox.readUInt32LE(0);
      const request = greetdReads(connection.inbox.subarray(0, 4 + length));
      connection.inbox = connection.inbox.subarray(4 + length);
      assert.equal(connection.outbox.length, 0, `${request.type} sent before the greeter read the reply to the request before it`);
      if (connection.requests === 0) assert.equal(request.type, "cancel_session", "every connection begins with cancel_session");
      connection.requests += 1;
      this.requests.push(request);
      if (request.type === "start_session" && this.lostStarts.length > 0) {
        const lost = this.lostStarts.shift();
        if (lost === "processed") this.handle(request);
        if (lost === "inflight") this.unfinished.push(request);
        this.end(connection);
        return;
      }
      connection.outbox.push(greetdWrites(this.handle(request)));
    }
  }

  finishStarts() {
    for (const request of this.unfinished.splice(0)) this.handle(request);
  }

  // greetd's end of a connection goes away; what it had not delivered is lost.
  end(connection) {
    connection.open = false;
    connection.ended = true;
    connection.outbox = [];
  }

  question() {
    const session = this.configuring;
    if (session.script.length === 0) return { type: "success" };
    return { type: "auth_message", auth_message_type: session.script[0].kind, auth_message: session.script[0].text };
  }

  handle(request) {
    const error = (description) => ({ type: "error", error_type: "error", description });
    switch (request.type) {
      case "create_session":
        if (this.alreadyOnce) {
          this.alreadyOnce = false;
          return error(ALREADY_CONFIGURING);
        }
        if (this.configuring !== null) return error(ALREADY_CONFIGURING);
        if (this.scheduled !== null) return error(ALREADY_SCHEDULED);
        this.configuring = { user: request.username, script: this.questions.map((q) => Object.assign({}, q)), first: true, failed: false };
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
        if (session === null) return error("no session active");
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

/** Login.qml and Greeter.qml around step(): one socket object per connection, the password between submit and greetd's first question, the field and the fade animations. */
class Greeter {
  constructor(greetd, available = true) {
    this.greetd = greetd;
    this.state = initial(available);
    this.trail = [this.state.ui];
    // The socket of the current connection ({ serial, phase: "connecting" | "open" | "failed", peer, bytes, offset }), null when closed.
    this.socket = null;
    // Ends of sockets the greeter closed itself, still to be reported with their serial.
    this.stale = [];
    this.animation = null;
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
    switch (wire(purpose)) {
      case "cancel_session":
        return { type: "cancel_session" };
      case "create_session":
        return { type: "create_session", username: USER };
      case "start_session":
        return { type: "start_session", cmd: SESSION, env: [] };
      case "post_auth_message_response":
        return { type: "post_auth_message_response", response: purpose === "answer" ? this.pending : purpose === "respond" ? this.typed : null };
      default:
        throw new Error(`unknown purpose ${purpose}`);
    }
  }

  run(effect) {
    if (effect.log !== undefined) {
      this.logs.push(effect.log);
    } else if (effect.send !== undefined) {
      assert.ok(this.socket?.phase === "open" && this.socket.peer.open, `${effect.send} written with no open connection`);
      const request = this.request(effect.send);
      let bytes;
      try {
        bytes = encode(request);
      } catch (error) {
        this.logs.push(`cannot encode ${request.type} (${effect.send}): ${error.message}`);
        this.dispatch({ type: "unsendable", detail: `${request.type} (${effect.send})` });
        return;
      }
      this.sent.push({ purpose: effect.send, request, ui: this.state.ui, event: this.lastEvent });
      this.greetd.receive(this.socket.peer, written(bytes));
    } else if (effect === "connect") {
      assert.equal(this.socket, null, "connect while a connection is in use");
      this.socket = { serial: this.state.connection, phase: "connecting", peer: null, bytes: Buffer.alloc(0), offset: 0 };
    } else if (effect === "disconnect") {
      assert.notEqual(this.socket, null, "disconnect with no connection");
      if (this.socket.peer !== null) this.socket.peer.open = false;
      this.stale.push(this.socket.serial);
      this.socket = null;
    } else if (effect === "fadeOut") {
      this.animation = "out";
    } else if (effect === "fadeIn") {
      this.animation = "in";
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
    const socket = this.socket;
    const peer = this.greetd.connect();
    if (peer === null) {
      socket.phase = "failed";
      this.dispatch({ type: "closed", connection: socket.serial });
      return;
    }
    socket.phase = "open";
    socket.peer = peer;
    this.dispatch({ type: "connected", connection: socket.serial });
  }

  // greetd's end of the current connection goes away; replies it had not delivered are lost.
  drop() {
    this.greetd.end(this.socket.peer);
    this.reportEnd();
  }

  reportEnd() {
    this.socket.phase = "failed";
    this.dispatch({ type: "closed", connection: this.socket.serial });
  }

  // One read from the socket: everything greetd has written so far, or only its next reply.
  deliver(all = true) {
    const socket = this.socket;
    const chunks = all ? socket.peer.outbox.splice(0) : socket.peer.outbox.splice(0, 1);
    socket.bytes = Buffer.concat([socket.bytes, ...chunks]);
    let result;
    try {
      result = read(socket.bytes, socket.offset);
    } catch (error) {
      this.dispatch({ type: "malformed", detail: error.message });
      return;
    }
    socket.offset = result.offset;
    for (const reply of result.replies) {
      if (this.socket !== socket || this.state.link !== "open") break;
      this.dispatch({ type: "reply", reply });
    }
  }

  fadeEnds() {
    const event = this.animation === "out" ? "fadedOut" : "fadedIn";
    this.animation = null;
    this.dispatch({ type: event });
  }

  // What the sockets do on their own, without the user, the timers or the fades.
  socketChoices() {
    const choices = [];
    const socket = this.socket;
    if (socket?.phase === "connecting") choices.push(() => this.settleConnect());
    if (this.stale.length > 0) choices.push(() => this.dispatch({ type: "closed", connection: this.stale.shift() }));
    if (socket?.phase === "open" && socket.peer.outbox.length > 0) choices.push((next) => this.deliver(next === undefined || next(2) === 0));
    if (socket?.phase === "open" && socket.peer.ended) choices.push(() => this.reportEnd());
    return choices;
  }

  pump() {
    for (let guard = 0; guard < 1000; guard++) {
      const choices = this.socketChoices();
      if (choices.length === 0) return;
      choices[0]();
    }
    throw new Error("pump did not settle");
  }

  purposes() {
    return this.sent.map((entry) => entry.purpose);
  }
}

// Ends the fades and fires the timers until the greeter needs the user.
function drain(greeter) {
  for (let guard = 0; guard < 200 && !greeter.quit; guard++) {
    greeter.pump();
    if (greeter.animation !== null) greeter.fadeEnds();
    else if (retrying(greeter.state)) greeter.dispatch({ type: "retry" });
    else if (deadlineKey(greeter.state) !== "") greeter.dispatch({ type: "deadline" });
    else return;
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
  assert.deepEqual(greeter.purposes(), ["check", "check", "create", "answer", "cleanup"]);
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
  assert.equal(greeter.animation, "out");
  assert.ok(!greeter.purposes().includes("start"));
  greeter.fadeEnds();
  greeter.pump();
  assert.equal(greeter.ui, "done");
  assert.deepEqual(greetd.scheduled, SESSION);
  assert.ok(greeter.remembered && greeter.quit);
  assert.deepEqual(greeter.trail, ["submit", "verifying", "fading", "launching", "done"]);
});

test("A: a password submitted before the connection check is only held; create_session goes out after the check's reply, one request at a time", () => {
  const greetd = new Greetd();
  greetd.configuring = { user: "left", script: [], first: false, failed: false };
  const greeter = new Greeter(greetd);
  greeter.submit(PASSWORD);
  assert.equal(greeter.ui, "verifying");
  assert.deepEqual(greeter.purposes(), []);
  greeter.settleConnect();
  assert.deepEqual(greeter.purposes(), ["check"]);
  assert.notEqual(deadlineKey(greeter.state), "");
  greeter.deliver();
  assert.deepEqual(greeter.purposes(), ["check", "create"]);
  greeter.pump();
  assert.deepEqual(greeter.purposes(), ["check", "create", "answer"]);
  assert.equal(greeter.ui, "fading");
});

test("A: a connection check greetd never answers ends at its deadline: the connection closes, unreachable retries, and a later login works", () => {
  const greetd = new Greetd();
  const greeter = new Greeter(greetd);
  greeter.submit(PASSWORD);
  greeter.settleConnect();
  greeter.socket.peer.outbox = [];
  assert.equal(deadlineKey(greeter.state), `request ${greeter.state.inflight.id}`);
  greeter.dispatch({ type: "deadline" });
  assert.equal(greeter.ui, "unreachable");
  assert.equal(greeter.state.reason, "timeout");
  assert.equal(greeter.socket, null);
  assert.equal(greeter.state.attempt, null);
  assert.ok(retrying(greeter.state));
  assert.deepEqual(greeter.purposes(), ["check"]);
  greeter.dispatch({ type: "retry" });
  greeter.pump();
  assert.equal(greeter.ui, "submit");
  greeter.submit(PASSWORD);
  greeter.pump();
  assert.equal(greeter.ui, "fading");
});

test("no GREETD_SOCK: unreachable from the start, never connecting", () => {
  const greeter = new Greeter(new Greetd(), false);
  assert.equal(greeter.ui, "unreachable");
  assert.equal(greeter.state.reason, "unavailable");
  assert.equal(retrying(greeter.state), false);
  greeter.dispatch({ type: "retry" });
  greeter.submit(PASSWORD);
  assert.equal(greeter.socket, null);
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

test("the authentication connection ending mid-attempt is unreachable at once; reconnecting cancels the orphaned session before submit reopens, and the next login works", () => {
  const greetd = new Greetd();
  const greeter = new Greeter(greetd);
  greeter.pump();
  greeter.submit(PASSWORD);
  greeter.settleConnect();
  greeter.deliver();
  assert.notEqual(greetd.configuring, null);
  greeter.drop();
  assert.equal(greeter.ui, "unreachable");
  assert.equal(greeter.state.reason, "disconnected");
  assert.notEqual(greetd.configuring, null, "greetd keeps a session whose connection ended");
  greeter.pump();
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
  greeter.fadeEnds();
  greeter.pump();
  assert.equal(greeter.ui, "returning");
  assert.equal(greeter.animation, "in");
  assert.equal(greeter.state.hint, "greeter.error.session_failed");
  assert.equal(greeter.state.detail, START_FAILURE);
  const before = greeter.sent.length;
  greeter.submit(PASSWORD);
  assert.equal(greeter.ui, "returning");
  assert.equal(greeter.sent.length, before);
  assert.equal(greeter.socket, null);
  greeter.fadeEnds();
  assert.equal(greeter.ui, "submit");
  greeter.submit(PASSWORD);
  greeter.pump();
  greeter.fadeEnds();
  greeter.pump();
  assert.equal(greeter.ui, "done");
  assert.deepEqual(greeter.trail, ["submit", "verifying", "fading", "launching", "returning", "submit", "verifying", "fading", "launching", "done"]);
});

test("B: a session start that times out, then fails while the card fades back in, reopens submit only once the fade has ended", () => {
  const greetd = new Greetd({ startFailures: 1 });
  const greeter = new Greeter(greetd);
  greeter.pump();
  greeter.submit(PASSWORD);
  greeter.pump();
  greeter.fadeEnds();
  assert.equal(greeter.ui, "launching");
  greeter.dispatch({ type: "deadline" });
  assert.equal(greeter.ui, "unreachable");
  assert.equal(greeter.animation, "in");
  greeter.pump();
  assert.equal(greeter.ui, "returning");
  greeter.submit(PASSWORD);
  assert.equal(greeter.ui, "returning");
  greeter.fadeEnds();
  assert.equal(greeter.ui, "submit");
  assert.deepEqual(greeter.trail, ["submit", "verifying", "fading", "launching", "unreachable", "returning", "submit"]);
});

test("a start_session whose reply is lost with its connection, whatever greetd did or is still doing with it, leaves the greeter unreachable for good: submit never reopens", () => {
  for (const lost of ["inflight", "unprocessed", "processed"]) {
    const greetd = new Greetd({ lostStarts: [lost] });
    const greeter = new Greeter(greetd);
    greeter.pump();
    greeter.submit(PASSWORD);
    greeter.pump();
    greeter.fadeEnds();
    assert.equal(greeter.ui, "launching");
    greeter.pump();
    assert.equal(greeter.ui, "unreachable", lost);
    const launched = greeter.trail.lastIndexOf("launching");
    drain(greeter);
    greetd.finishStarts();
    drain(greeter);
    assert.equal(greeter.ui, "unreachable", `${lost}: trail ${greeter.trail.join(" ")}`);
    assert.ok(!greeter.trail.slice(launched).includes("submit"), `${lost}: trail ${greeter.trail.join(" ")}`);
    assert.equal(greeter.quit, false, lost);
    greeter.submit(PASSWORD);
    assert.equal(greeter.ui, "unreachable", lost);
    assert.ok(greeter.logs.some((log) => log.includes("start_session")), lost);
  }
});

test("results that come long after the deadline on a connection that stays open are taken as they are, and greetd gets no cancel_session meanwhile", () => {
  for (const [late, password, startFailures] of [
    ["create", PASSWORD, 0],
    ["answer", PASSWORD, 0],
    ["answer", WRONG, 0],
    ["start", PASSWORD, 0],
    ["start", PASSWORD, 1],
  ]) {
    const greetd = new Greetd({ startFailures });
    const greeter = new Greeter(greetd);
    greeter.pump();
    greeter.submit(password);
    greeter.settleConnect();
    const where = `${late} ${password} ${startFailures}`;
    for (let guard = 0; greeter.state.inflight?.purpose !== late; guard++) {
      assert.ok(guard < 20, where);
      if (greeter.animation !== null) greeter.fadeEnds();
      else greeter.deliver(false);
    }
    const sent = greetd.requests.length;
    const held = greeter.socket.peer.outbox.splice(0);
    assert.equal(held.length, 1, where);
    for (let round = 0; round < 5 && deadlineKey(greeter.state) !== ""; round++) greeter.dispatch({ type: "deadline" });
    assert.equal(greeter.ui, "unreachable", where);
    assert.equal(greeter.state.reason, "timeout", where);
    if (greeter.animation !== null) greeter.fadeEnds();
    assert.equal(greeter.socket?.phase, "open", `${where}: the connection is kept`);
    greeter.socket.peer.outbox.push(...held);
    greeter.pump();
    if (greeter.animation !== null) greeter.fadeEnds();
    greeter.pump();
    if (password === WRONG || startFailures > 0) {
      assert.equal(greeter.ui, "submit", where);
      assert.equal(greeter.state.hint, password === WRONG ? "greeter.error.auth_failed" : "greeter.error.session_failed", where);
    } else {
      if (greeter.ui === "fading") greeter.fadeEnds();
      greeter.pump();
      assert.equal(greeter.ui, "done", `${where}: trail ${greeter.trail.join(" ")}`);
      assert.deepEqual(greetd.scheduled, SESSION, where);
    }
    const meanwhile = greetd.requests.slice(sent).map((request) => request.type);
    // The only cancel_session is the cleanup after a late authentication failure.
    assert.deepEqual(meanwhile.filter((type) => type === "cancel_session"), password === WRONG ? ["cancel_session"] : [], `${where}: ${meanwhile}`);
    if (password === WRONG) assert.equal(meanwhile.at(-1), "cancel_session", where);
  }
});

test("a cancel_session past its deadline on an established connection (rebuild, cleanup) keeps the connection and the request; its late reply carries on", () => {
  for (const [late, password] of [
    ["rebuild", PASSWORD],
    ["rebuild", WRONG],
    ["cleanup", WRONG],
  ]) {
    const greetd = new Greetd({ alreadyOnce: late === "rebuild" });
    const greeter = new Greeter(greetd);
    greeter.pump();
    greeter.submit(password);
    greeter.settleConnect();
    const where = `${late} ${password}`;
    for (let guard = 0; greeter.state.inflight?.purpose !== late; guard++) {
      assert.ok(guard < 20, where);
      greeter.deliver(false);
    }
    const sent = greetd.requests.length;
    const held = greeter.socket.peer.outbox.splice(0);
    assert.equal(held.length, 1, where);
    for (let round = 0; round < 5 && deadlineKey(greeter.state) !== ""; round++) greeter.dispatch({ type: "deadline" });
    assert.equal(greeter.ui, "unreachable", where);
    assert.equal(greeter.state.reason, "timeout", where);
    assert.equal(greeter.socket?.phase, "open", `${where}: the connection is kept`);
    assert.equal(retrying(greeter.state), false, where);
    greeter.socket.peer.outbox.push(...held);
    greeter.pump();
    if (password === PASSWORD) {
      assert.equal(greeter.ui, "fading", `${where}: trail ${greeter.trail.join(" ")}`);
      greeter.fadeEnds();
      greeter.pump();
      assert.equal(greeter.ui, "done", where);
    } else {
      assert.equal(greeter.ui, "submit", `${where}: trail ${greeter.trail.join(" ")}`);
      assert.equal(greeter.state.hint, "greeter.error.auth_failed", where);
    }
    const meanwhile = greetd.requests.slice(sent).map((request) => request.type);
    assert.deepEqual(meanwhile, { rebuild: password === PASSWORD ? ["create_session", "post_auth_message_response", "start_session"] : ["create_session", "post_auth_message_response", "cancel_session"], cleanup: [] }[late], `${where}: ${meanwhile}`);
  }
});

test("D: a password that cannot be encoded ends the attempt like a broken connection, without logging it; a retry recovers and the next login works", () => {
  for (const oversize of ["\u0001".repeat(MAX_ANSWER_LENGTH * 2), "密".repeat(11000), "a\ud800"]) {
    const greetd = new Greetd();
    const greeter = new Greeter(greetd);
    greeter.pump();
    greeter.submit(oversize);
    greeter.pump();
    assert.equal(greeter.ui, "unreachable");
    assert.equal(greeter.state.reason, "protocol");
    assert.equal(greeter.socket, null);
    assert.ok(retrying(greeter.state));
    assert.ok(greeter.logs.every((log) => !log.includes(oversize)));
    drain(greeter);
    assert.equal(greeter.ui, "submit");
    greeter.submit(PASSWORD);
    greeter.pump();
    assert.equal(greeter.ui, "fading");
  }
});

test("E: well-formed PAM messages adding up to over MAX_CONNECTION_BYTES break the connection; a retry recovers, and fewer go through", () => {
  const info = (n) => Array.from({ length: n }, (_, i) => ({ kind: "info", text: `${i} ${"x".repeat(2000)}` }));
  const flood = new Greetd({ questions: info(150).concat([{ kind: "secret", text: "Password:" }]) });
  const greeter = new Greeter(flood);
  greeter.pump();
  greeter.submit(PASSWORD);
  greeter.pump();
  assert.equal(greeter.ui, "unreachable");
  assert.equal(greeter.state.reason, "protocol");
  assert.equal(greeter.socket, null);
  flood.questions = [{ kind: "secret", text: "Password:" }];
  drain(greeter);
  greeter.submit(PASSWORD);
  greeter.pump();
  assert.equal(greeter.ui, "fading");
  const many = new Greeter(new Greetd({ questions: info(100).concat([{ kind: "secret", text: "Password:" }]) }));
  many.pump();
  many.submit(PASSWORD);
  many.pump();
  assert.equal(many.ui, "fading");
});

test("F: a reply with an encoded surrogate (ED A0 80) is a protocol fault that closes the connection; a retry recovers", () => {
  const greetd = new Greetd();
  const greeter = new Greeter(greetd);
  greeter.pump();
  greeter.submit(PASSWORD);
  greeter.settleConnect();
  greeter.socket.peer.outbox = [
    prefixed(Buffer.concat([Buffer.from('{"type":"success"'), Buffer.from(',"x":"'), Buffer.from([0xed, 0xa0, 0x80]), Buffer.from('"}')])),
  ];
  greeter.deliver();
  assert.equal(greeter.ui, "unreachable");
  assert.equal(greeter.state.reason, "protocol");
  assert.equal(greeter.socket, null);
  drain(greeter);
  greeter.submit(PASSWORD);
  greeter.pump();
  assert.equal(greeter.ui, "fading");
});

test("a session greetd still configures is rebuilt under verifying with the one password, and the right password starts the session", () => {
  const greetd = new Greetd({ alreadyOnce: true });
  const greeter = new Greeter(greetd);
  greeter.pump();
  greeter.field = PASSWORD;
  greeter.submit(PASSWORD);
  greeter.pump();
  assert.deepEqual(greeter.purposes(), ["check", "check", "create", "rebuild", "create", "answer"]);
  assert.equal(greeter.field, PASSWORD, "the field is not emptied");
  greeter.fadeEnds();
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

test("no result by the deadline is unreachable without cancelling, with no further deadline; a late failure reopens submit and a late success logs in", () => {
  for (const password of [WRONG, PASSWORD]) {
    const greetd = new Greetd();
    const greeter = new Greeter(greetd);
    greeter.pump();
    greeter.submit(password ?? PASSWORD);
    greeter.settleConnect();
    greeter.deliver();
    assert.equal(greeter.state.inflight.purpose, "create");
    greeter.dispatch({ type: "deadline" });
    assert.equal(greeter.ui, "unreachable");
    assert.equal(greeter.state.reason, "timeout");
    assert.equal(retrying(greeter.state), false, "the attempt is still in progress");
    assert.equal(deadlineKey(greeter.state), "", "the late reply is waited for without a deadline");
    greeter.pump();
    if (password === WRONG) {
      assert.equal(greeter.ui, "submit");
      assert.equal(greeter.state.hint, "greeter.error.auth_failed");
    } else {
      assert.equal(greeter.ui, "fading");
      greeter.fadeEnds();
      greeter.pump();
      assert.equal(greeter.ui, "done");
    }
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
  assert.deepEqual(greeter.purposes(), ["check", "check", "create", "ack", "answer", "ack"]);
  assert.ok(greeter.logs.includes("greetd info: Welcome") && greeter.logs.includes("greetd error: Your password expires soon"));
  greeter.submit(ANSWER);
  assert.equal(greeter.ui, "verifying");
  greeter.pump();
  assert.equal(greeter.ui, "fading");
});

test("random runs keep the flow's invariants", () => {
  const reached = new Set();
  for (let seed = 1; seed <= 3000; seed++) {
    const next = generator(seed);
    const greetd = new Greetd({
      up: next(5) !== 0,
      startFailures: next(3),
      lostStarts: [[], ["processed"], ["unprocessed"], ["inflight"], ["unprocessed", "inflight"]][next(5)],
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
    const where = () => `seed ${seed}, trail ${greeter.trail.join(" ")}, state ${JSON.stringify(greeter.state)}`;
    const check = (before, event) => {
      const { state } = greeter;
      reached.add(state.ui);
      assert.notEqual(state.reason, "protocol", `${where()}: greetd's replies were taken for a protocol error: ${greeter.logs.join("; ")}`);
      for (const log of greeter.logs) for (const secret of [PASSWORD, WRONG, ANSWER]) assert.ok(!log.includes(secret), `${where()}: a password in the log: ${log}`);
      // Nothing waits on nothing: a state the user cannot act in has a deadline, the retry timer or a fade running, or a request
      // in flight on an open connection; or a session start is unknown, which keeps the greeter unreachable for good.
      if (!["submit", "respond", "done"].includes(state.ui))
        assert.ok(deadlineKey(state) !== "" || retrying(state) || greeter.animation !== null || (state.inflight !== null && state.link === "open") || state.startUnknown, `${where()}: no timer runs`);
      if (state.startUnknown) assert.ok(state.ui === "unreachable" && state.link === "closed" && !retrying(state), `${where()}: a session start is unknown`);
      // An open connection always has a request in flight or waits on the user or the fade-out.
      if (state.link === "open") assert.ok(state.inflight !== null || ["respond", "fading", "done"].includes(state.ui), `${where()}: an idle open connection`);
      assert.equal(state.link === "closed", greeter.socket === null, `${where()}: link ${state.link} with socket ${greeter.socket?.phase}`);
      assert.equal(greeter.animation, { toOut: "out", toIn: "in" }[state.fade] ?? null, `${where()}: fade ${state.fade} with animation ${greeter.animation}`);
      if (state.ui === "submit") assert.equal(state.fade, "in", `${where()}: submit while not faded in`);
      if (state.ui === "submit" && before.ui !== "submit") {
        assert.ok(before.fade === "in" || event === "fadedIn", `${where()}: submit opened by ${event} before the fade-in ended`);
        assert.ok(greetd.scheduled === null && greetd.unfinished.length === 0, `${where()}: submit while greetd has a session scheduled or still starting`);
        const leftover = greetd.configuring;
        assert.ok(leftover === null || (leftover.failed && state.inflight?.purpose === "cleanup"), `${where()}: submit while greetd still authenticates a session`);
      }
    };
    for (let round = 0; round < 80 && !greeter.quit; round++) {
      const choices = greeter.socketChoices();
      if (greeter.socket?.phase === "open" && greeter.socket.peer.open && next(8) === 0) choices.push(() => greeter.drop());
      choices.push(() => {
        greetd.up = !greetd.up;
      });
      choices.push(() => {
        const value = [PASSWORD, WRONG, ANSWER][next(3)];
        submitted.push({ value, ui: greeter.ui });
        greeter.submit(value);
      });
      if (greeter.animation !== null) choices.push(() => greeter.fadeEnds());
      if (deadlineKey(greeter.state) !== "") choices.push(() => greeter.dispatch({ type: "deadline" }));
      if (retrying(greeter.state)) choices.push(() => greeter.dispatch({ type: "retry" }));
      if (greetd.unfinished.length > 0) choices.push(() => greetd.finishStarts());
      const before = greeter.state;
      const sentBefore = greeter.sent.length;
      choices[next(choices.length)](next);
      check(before, greeter.lastEvent);
      for (const entry of greeter.sent.slice(sentBefore)) {
        if (entry.purpose === "start") assert.ok(entry.ui === "launching" && entry.event === "fadedOut", `${where()}: start_session outside the end of the fade-out`);
        if (entry.purpose === "answer") assert.equal(entry.request.response, submitted.filter((s) => s.ui === "submit").at(-1).value, `${where()}: the answer is not the password submitted`);
        if (entry.purpose === "respond") assert.equal(entry.request.response, submitted.at(-1).value, `${where()}: a response that is not the field's text`);
      }
    }
    // With greetd up, the fades ending and the timers firing, every run ends where the user can act, or in the session.
    greetd.up = true;
    for (let guard = 0; guard < 300 && !greeter.quit; guard++) {
      const choices = greeter.socketChoices();
      if (choices.length === 0 && greeter.animation !== null) choices.push(() => greeter.fadeEnds());
      if (choices.length === 0 && retrying(greeter.state)) choices.push(() => greeter.dispatch({ type: "retry" }));
      if (choices.length === 0 && deadlineKey(greeter.state) !== "") choices.push(() => greeter.dispatch({ type: "deadline" }));
      if (choices.length === 0) break;
      const before = greeter.state;
      choices[0]();
      check(before, greeter.lastEvent);
    }
    assert.ok(["submit", "respond", "done"].includes(greeter.ui) || greeter.state.startUnknown, `${where()}: stuck in ${greeter.ui}`);
    if (greeter.ui === "done") assert.notEqual(greetd.scheduled, null, `${where()}: done with no session scheduled`);
  }
  assert.deepEqual([...reached].sort(), ["done", "fading", "launching", "respond", "returning", "submit", "unreachable", "verifying"]);
});
