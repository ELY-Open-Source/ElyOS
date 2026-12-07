// The greeter's login flow (greeter/login.mjs) against a model of Quickshell 0.3.2's Greetd (src/services/greetd/connection.cpp) talking to greetd 0.10.3 (greetd/src/context.rs, server.rs).
import assert from "node:assert/strict";
import { test } from "node:test";
import { faded, initial, step, waiting } from "../../greeter/login.mjs";

const PASSWORD = "right";
const ALREADY = "a session is already being configured";

/** A fixed-seed generator: next(n) is an integer in [0, n). */
function generator(seed) {
  let state = seed;
  return (n) => {
    state = (state * 1103515245 + 12345) % 2147483648;
    return Math.floor((state / 2147483648) * n);
  };
}

/**
 * greetd's context for one greeter: the session being configured (its remaining questions, whether the password is right,
 * whether starting it fails) and the requests and replies in flight on the one socket, in order.
 */
class Greetd {
  constructor(options) {
    this.options = options;
    this.configuring = options.leftover ? { questions: [], right: true, failed: false } : null;
    this.scheduled = false;
    this.requests = [];
    this.replies = [];
    this.answers = [];
  }

  // Handles the oldest request, as server.rs's client_handler does.
  serve() {
    const request = this.requests.shift();
    this.replies.push(this.handle(request));
  }

  question() {
    const session = this.configuring;
    if (session.failed) return { type: "error", error_type: "error", description: "session failed" };
    if (session.questions.length === 0) return { type: "success" };
    return { type: "auth_message", auth_message_type: session.questions[0] };
  }

  handle(request) {
    switch (request.type) {
      case "create_session":
        if (this.configuring !== null) return { type: "error", error_type: "error", description: ALREADY };
        this.configuring = { questions: [...this.options.questions], right: this.options.right, first: true, failed: false };
        return this.question();
      case "post_auth_message_response": {
        const session = this.configuring;
        if (session === null || session.questions.length === 0) return { type: "error", error_type: "error", description: "no question" };
        const kind = session.questions.shift();
        if (kind === "secret" && session.first) {
          session.first = false;
          this.answers.push(request.response);
          if (request.response !== PASSWORD || !session.right) return { type: "error", error_type: "auth_error", description: "Authentication failure" };
        }
        return this.question();
      }
      case "cancel_session":
        this.configuring = null;
        return { type: "success" };
      case "start_session": {
        const session = this.configuring;
        this.configuring = null;
        if (session === null || session.questions.length > 0) return { type: "error", error_type: "error", description: "session is not ready" };
        if (this.options.startFails) return { type: "error", error_type: "error", description: "session start failed" };
        this.scheduled = true;
        return { type: "success" };
      }
      default:
        throw new Error(`greetd model: unknown request ${request.type}`);
    }
  }
}

/** Quickshell 0.3.2's GreetdConnection, line by line; its signals go to emit. */
class Quickshell {
  constructor(greetd, connected, emit) {
    this.greetd = greetd;
    this.connected = connected;
    this.emit = emit;
    this.state = "Inactive";
    this.responseRequired = false;
    this.user = "";
    this.refused = [];
  }

  send(request) {
    if (this.connected) this.greetd.requests.push(request);
  }

  setState(state) {
    this.state = state;
    this.emit({ type: "backend", state });
  }

  createSession(user) {
    this.user = user;
    this.setActive(true);
  }

  setActive(active) {
    if (!this.connected) return;
    if (active === (this.state !== "Inactive")) return;
    if (active) {
      this.send({ type: "create_session", username: this.user });
      this.setState("Authenticating");
    } else {
      this.send({ type: "cancel_session" });
      this.setInactive();
    }
  }

  setInactive() {
    this.responseRequired = false;
    this.setState("Inactive");
  }

  respond(response) {
    if (!this.responseRequired) throw new Error("respond() without a required response: Quickshell would log it and send nothing");
    this.send({ type: "post_auth_message_response", response });
    this.responseRequired = false;
  }

  launch() {
    if (this.state !== "ReadyToLaunch") {
      this.refused.push(this.state);
      return;
    }
    this.state = "Launching";
    this.send({ type: "start_session", cmd: ["ely-session"], env: [] });
  }

  // onSocketReady for one reply.
  read() {
    const reply = this.greetd.replies.shift();
    if (reply.type === "success") {
      if (this.state === "Authenticating") {
        this.setState("ReadyToLaunch");
        this.emit({ type: "ready" });
      } else if (this.state === "Launching") {
        this.setState("Launched");
        this.emit({ type: "launched" });
      } else this.setActive(false);
    } else if (reply.type === "error") {
      if (reply.error_type === "error" && reply.description === ALREADY) {
        this.setActive(false);
        this.setActive(true);
        return;
      }
      if (reply.error_type === "auth_error") {
        this.emit({ type: "authFailure" });
        this.setActive(false);
      } else this.emit({ type: "error", detail: reply.description });
      this.setInactive();
    } else {
      const required = reply.auth_message_type === "secret" || reply.auth_message_type === "visible";
      this.responseRequired = required;
      this.emit({ type: "prompt", required });
      if (!required) this.send({ type: "post_auth_message_response" });
    }
  }
}

/** The greeter: the machine of login.mjs, with Login.qml's handling of its effects, over the Quickshell model. */
class Greeter {
  constructor(options) {
    this.greetd = new Greetd(options);
    this.state = initial(options.reachable);
    this.trail = [this.state.ui];
    this.field = "";
    this.effects = [];
    this.qs = new Quickshell(this.greetd, options.reachable, (event) => this.dispatch(event));
  }

  dispatch(event) {
    const before = this.state;
    const { state, effects } = step(this.state, event);
    this.state = state;
    if (state.ui !== before.ui) this.trail.push(state.ui);
    for (const effect of effects) {
      this.effects.push({ effect, event: event.type, from: before.ui, to: state.ui });
      if (effect === "create") {
        this.qs.createSession("ely");
        this.dispatch({ type: "created", authenticating: this.qs.state === "Authenticating" });
      } else if (effect === "answer" || effect === "respond") this.qs.respond(this.field);
      else if (effect === "clear") this.field = "";
      else if (effect === "launch") this.qs.launch();
    }
  }

  type(text) {
    if (["submit", "respond"].includes(this.state.ui)) this.field = text;
  }

  submit() {
    if (this.field !== "") this.dispatch({ type: "submit" });
  }

  lose() {
    this.qs.connected = false;
    this.greetd.requests.length = 0;
    this.greetd.replies.length = 0;
    this.dispatch({ type: "lost" });
  }

  // Lets greetd and Quickshell exchange everything in flight.
  settle() {
    while (this.greetd.requests.length > 0 || this.greetd.replies.length > 0) {
      if (this.greetd.requests.length > 0) this.greetd.serve();
      else this.qs.read();
    }
  }

  // Runs the fade-out to its end when it is running.
  fade() {
    if (this.state.ui === "fading") this.dispatch({ type: "fadedOut" });
  }
}

function login(options, password = PASSWORD) {
  const greeter = new Greeter({ reachable: true, questions: ["secret"], right: true, ...options });
  greeter.type(password);
  greeter.submit();
  greeter.settle();
  return greeter;
}

test("a wrong password goes back to submit with greeter.error.auth_failed, an empty field and a shake, and the right one then logs in", () => {
  const greeter = login({}, "wrong");
  assert.equal(greeter.state.ui, "submit");
  assert.equal(greeter.state.hint, "greeter.error.auth_failed");
  assert.equal(greeter.field, "");
  assert.ok(greeter.effects.some(({ effect }) => effect === "shake"));
  greeter.type(PASSWORD);
  greeter.submit();
  greeter.settle();
  assert.equal(greeter.state.ui, "fading");
  greeter.fade();
  greeter.settle();
  assert.equal(greeter.state.ui, "done");
  assert.ok(greeter.greetd.scheduled);
  assert.deepEqual(greeter.trail, ["submit", "verifying", "submit", "verifying", "fading", "launching", "done"]);
});

test("without a connection to greetd the greeter starts unreachable, and a submit does nothing", () => {
  const greeter = new Greeter({ reachable: false, questions: ["secret"], right: true });
  assert.equal(greeter.state.ui, "unreachable");
  greeter.type(PASSWORD);
  greeter.submit();
  assert.deepEqual(greeter.trail, ["unreachable"]);
});

test("a submit while Greetd is not connected becomes unreachable at once, not verifying", () => {
  const greeter = new Greeter({ reachable: true, questions: ["secret"], right: true });
  greeter.qs.connected = false;
  greeter.type(PASSWORD);
  greeter.submit();
  assert.equal(greeter.state.ui, "unreachable");
  assert.equal(greeter.state.reason, "not-connected");
});

test("a connection lost during authentication leaves verifying for unreachable, and nothing reopens submit", () => {
  const greeter = new Greeter({ reachable: true, questions: ["secret"], right: true });
  greeter.type(PASSWORD);
  greeter.submit();
  greeter.lose();
  assert.equal(greeter.state.ui, "unreachable");
  assert.equal(greeter.state.reason, "disconnected");
  greeter.dispatch({ type: "timeout" });
  assert.equal(greeter.state.ui, "unreachable");
});

test("a failed session start fades back to submit with greeter.error.session_failed and its detail, and the next login succeeds", () => {
  const greeter = login({ startFails: true });
  greeter.fade();
  greeter.settle();
  assert.equal(greeter.state.ui, "submit");
  assert.equal(greeter.state.hint, "greeter.error.session_failed");
  assert.equal(greeter.state.detail, "session start failed");
  assert.equal(faded(greeter.state.ui), false);
  greeter.greetd.options.startFails = false;
  greeter.submit();
  greeter.settle();
  greeter.fade();
  greeter.settle();
  assert.equal(greeter.state.ui, "done");
  assert.deepEqual(greeter.trail, ["submit", "verifying", "fading", "launching", "submit", "verifying", "fading", "launching", "done"]);
});

test("a rebuilt session stays verifying, answers the new prompt with the same password, and ends right on a failure", () => {
  const greeter = login({ leftover: true, right: false });
  assert.deepEqual(greeter.trail, ["submit", "verifying", "submit"]);
  assert.equal(greeter.state.hint, "greeter.error.auth_failed");
  assert.deepEqual(greeter.greetd.answers, [PASSWORD]);
  assert.ok(greeter.effects.some(({ effect }) => effect.log === "greetd rebuilt the session"));
});

test("a rebuilt session whose password is right never opens submit: Quickshell drops the success and the timeout makes it unreachable", () => {
  const greeter = login({ leftover: true });
  assert.deepEqual(greeter.greetd.answers, [PASSWORD]);
  assert.equal(greeter.state.ui, "verifying");
  assert.equal(greeter.greetd.configuring, null);
  greeter.dispatch({ type: "timeout" });
  assert.deepEqual(greeter.trail, ["submit", "verifying", "unreachable"]);
});

test("a timeout makes verifying unreachable; a late success still fades out and launches, a late failure reopens submit", () => {
  for (const right of [true, false]) {
    const greeter = new Greeter({ reachable: true, questions: ["secret"], right });
    greeter.type(PASSWORD);
    greeter.submit();
    greeter.dispatch({ type: "timeout" });
    assert.equal(greeter.state.ui, "unreachable");
    greeter.settle();
    if (right) {
      greeter.fade();
      greeter.settle();
      assert.deepEqual(greeter.trail, ["submit", "verifying", "unreachable", "fading", "launching", "done"]);
    } else assert.deepEqual(greeter.trail, ["submit", "verifying", "unreachable", "submit"]);
  }
});

test("a timeout while launching makes it unreachable and fades back in; the late launch still completes", () => {
  const greeter = login({});
  greeter.fade();
  assert.equal(greeter.state.ui, "launching");
  greeter.dispatch({ type: "timeout" });
  assert.equal(greeter.state.ui, "unreachable");
  assert.equal(faded(greeter.state.ui), false);
  greeter.settle();
  assert.equal(greeter.state.ui, "done");
});

test("a second required prompt asks the user, whose answer goes to the same authentication", () => {
  const greeter = new Greeter({ reachable: true, questions: ["info", "secret", "secret"], right: true });
  greeter.type(PASSWORD);
  greeter.submit();
  greeter.settle();
  assert.equal(greeter.state.ui, "respond");
  assert.equal(greeter.field, "");
  greeter.type("code");
  greeter.submit();
  assert.equal(greeter.state.ui, "verifying");
  greeter.settle();
  assert.equal(greeter.state.ui, "fading");
  assert.deepEqual(greeter.greetd.answers, [PASSWORD]);
});

// One random run: greetd's behaviour, the order in which requests, replies, timeouts, fades, typing and lost connections happen.
function randomRun(seed) {
  const next = generator(seed);
  const pick = (list) => list[next(list.length)];
  const greeter = new Greeter({
    reachable: next(8) > 0,
    leftover: next(4) === 0,
    right: next(3) > 0,
    startFails: next(4) === 0,
    questions: pick([["secret"], ["info", "secret"], ["secret", "secret"], ["error", "secret"], []]),
  });
  // Whether the backend has an authentication of an attempt the greeter has not seen end.
  let open = false;
  const states = [greeter.state];
  for (let i = 0; i < 60 && greeter.state.ui !== "done"; i++) {
    const actions = ["type", "submit", "timeout", "fade"];
    if (greeter.greetd.requests.length > 0) actions.push("serve", "serve", "serve");
    if (greeter.greetd.replies.length > 0) actions.push("read", "read", "read");
    if (next(30) === 0) actions.push("lose");
    const action = pick(actions);
    const before = greeter.state;
    if (action === "type") greeter.type(pick([PASSWORD, "wrong", "code"]));
    else if (action === "submit") greeter.submit();
    else if (action === "timeout") {
      if (waiting(greeter.state.ui)) greeter.dispatch({ type: "timeout" });
    } else if (action === "fade") greeter.fade();
    else if (action === "serve") greeter.greetd.serve();
    else if (action === "read") greeter.qs.read();
    else greeter.lose();
    if (before.ui === "submit" && greeter.state.ui === "verifying") open = true;
    if (greeter.state.attempt === null && before.attempt !== null) open = false;
    states.push(greeter.state);
    // Rule 2: submit is never open while an attempt the greeter started has not ended with a result.
    assert.ok(!(greeter.state.ui === "submit" && open), `seed ${seed}: submit while an attempt is open`);
  }
  return { greeter, states };
}

test("property: the UI never opens submit during an attempt, waits only where a timeout leads out, launches only after the fade and only when Greetd is ready, and answers the password once per conversation", () => {
  const seen = new Set();
  for (let seed = 1; seed <= 3000; seed++) {
    const { greeter, states } = randomRun(seed);
    for (const state of states) seen.add(state.ui);
    for (const { effect, event, from } of greeter.effects) {
      if (effect === "launch") assert.equal(`${event} ${from}`, "fadedOut fading", `seed ${seed}`);
      if (effect === "respond") assert.equal(from, "respond", `seed ${seed}`);
    }
    for (const [i, { effect, from, to }] of greeter.effects.entries()) {
      // The submitted password is answered once, unless greetd rebuilt the session in between.
      if (effect !== "answer") continue;
      const later = greeter.effects.slice(i + 1);
      const nextCreate = later.findIndex(({ effect }) => effect === "create" || effect.log === "greetd rebuilt the session");
      const until = nextCreate === -1 ? later : later.slice(0, nextCreate);
      assert.ok(!until.some(({ effect }) => effect === "answer"), `seed ${seed}: a second answer from ${from} to ${to}`);
    }
    for (const state of states) {
      if (!waiting(state.ui)) continue;
      const { state: after } = step(state, { type: "timeout" });
      assert.equal(after.ui, "unreachable", `seed ${seed}: a timeout does not end ${state.ui}`);
    }
    assert.deepEqual(greeter.qs.refused, [], `seed ${seed}: launch() outside ReadyToLaunch`);
    for (const answer of greeter.greetd.answers) assert.ok([PASSWORD, "wrong", "code"].includes(answer), `seed ${seed}`);
  }
  assert.deepEqual([...seen].sort(), ["done", "fading", "launching", "respond", "submit", "unreachable", "verifying"]);
});

test("unknown events are errors", () => {
  assert.throws(() => step(initial(true), { type: "nonsense" }), /unknown event/);
});
