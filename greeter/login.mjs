// The login flow of docs/design.md section 4 ("登录流程") as a pure function of Quickshell 0.3.2's Greetd signals; Login.qml keeps the password and carries out the effects.

/**
 * UI states: "submit" (可提交), "verifying" (验证中), "respond" (要求回应), "fading" (淡出中), "launching" (启动会话),
 * "unreachable" (连不上), and "done" once greetd has taken the session and the greeter is quitting.
 * attempt is the authentication the backend may still be running, null once a final result has ended it:
 * answered (the password went to its first required prompt), dropped (Greetd went Inactive during it without a result).
 * backend is Greetd's last state. acks counts the cancel_session requests Greetd sent on its own whose success has not been
 * seen: Greetd reads such a success as authentication success when it arrives while Authenticating (connection.cpp, onSocketReady).
 */
export function initial(reachable) {
  return {
    ui: reachable ? "submit" : "unreachable",
    reason: reachable ? "" : "unavailable",
    hint: "",
    detail: "",
    attempt: null,
    backend: "Inactive",
    afterError: false,
    acks: 0,
  };
}

/** Whether the greeter is faded out to color.wallpaper.base in this UI state. */
export function faded(ui) {
  return ui === "fading" || ui === "launching" || ui === "done";
}

/** Whether a timeout for a missing result runs in this UI state. */
export function waiting(ui) {
  return ui === "verifying" || ui === "launching";
}

// A copy of base with changes; Qt's JavaScript has no object spread.
function set(base, changes) {
  return Object.assign({}, base, changes);
}

const same = (state) => ({ state, effects: [] });

// A reply Greetd reports was sent after every earlier one, so the successes for earlier cancels have all arrived.
const replied = (state) => set(state, { acks: 0 });

function backend(state, next) {
  const { attempt } = state;
  let changed = set(state, { backend: next, afterError: false });
  // Leaving a session for Inactive other than after an error is setActive(false), which sends cancel_session.
  if (next === "Inactive" && state.backend !== "Inactive") {
    if (!state.afterError) changed = set(changed, { acks: state.acks + 1 });
    if (attempt !== null) changed = set(changed, { attempt: set(attempt, { dropped: true }) });
    return same(changed);
  }
  // Inactive then Authenticating during an attempt is Greetd rebuilding the session after "a session is already being configured".
  if (next === "Authenticating" && attempt !== null && attempt.dropped)
    return { state: set(changed, { attempt: { answered: false, dropped: false } }), effects: [{ log: "greetd rebuilt the session" }] };
  return same(changed);
}

/**
 * Events: submit (Enter or the button, with a non-empty field); created { authenticating } (Greetd.createSession returned,
 * authenticating is whether Greetd.state became Authenticating); backend { state } (Greetd.stateChanged, the GreetdState name);
 * prompt { required } (Greetd.authMessage); ready (readyToLaunch); fadedOut (the fade-out animation ended); launched;
 * authFailure; error { detail }; timeout; lost (the connection to greetd failed or ended).
 * Effects: create (Greetd.createSession for the selected user), answer (respond with the password),
 * respond (respond with the field's text), clear (empty the field), shake, launch (Greetd.launch), plus log entries { log }.
 */
export function step(state, event) {
  const { attempt } = state;
  switch (event.type) {
    case "submit":
      if (state.ui === "submit")
        return { state: set(state, { ui: "verifying", hint: "", detail: "", attempt: { answered: false, dropped: false } }), effects: ["create"] };
      if (state.ui === "respond") return { state: set(state, { ui: "verifying" }), effects: ["respond"] };
      return same(state);
    case "created":
      // Greetd only becomes Authenticating at once when its socket is connected; otherwise it waits for a connection that may never come.
      if (attempt !== null && state.ui === "verifying" && !event.authenticating)
        return { state: set(state, { ui: "unreachable", reason: "not-connected" }), effects: [{ log: "greetd is not connected" }] };
      return same(state);
    case "backend":
      return backend(state, event.state);
    case "prompt": {
      const now = replied(state);
      if (!event.required || attempt === null) return same(now);
      if (!attempt.answered) return { state: set(now, { attempt: set(attempt, { answered: true }) }), effects: ["answer"] };
      return { state: set(now, { ui: "respond", reason: "" }), effects: ["clear"] };
    }
    case "ready":
      if (state.acks > 0) return { state: set(state, { acks: state.acks - 1 }), effects: [{ log: "ignoring the success greetd sent for a cancel_session" }] };
      if (attempt === null) return same(state);
      return same(set(state, { ui: "fading", reason: "" }));
    case "fadedOut":
      if (state.ui === "fading") return { state: set(state, { ui: "launching" }), effects: ["launch"] };
      return same(state);
    case "launched":
      return same(set(replied(state), { ui: "done", reason: "", attempt: null }));
    case "authFailure":
      if (attempt === null) return same(replied(state));
      return {
        state: set(replied(state), { ui: "submit", reason: "", hint: "greeter.error.auth_failed", detail: "", attempt: null }),
        effects: ["clear", "shake"],
      };
    case "error": {
      const now = set(replied(state), { afterError: true });
      if (attempt === null) return same(now);
      return same(set(now, { ui: "submit", reason: "", hint: "greeter.error.session_failed", detail: event.detail, attempt: null }));
    }
    case "timeout":
      if (waiting(state.ui)) return { state: set(state, { ui: "unreachable", reason: "timeout" }), effects: [{ log: "no result from greetd in time" }] };
      return same(state);
    case "lost":
      if (state.ui === "done" || state.ui === "unreachable") return same(state);
      return { state: set(state, { ui: "unreachable", reason: "disconnected" }), effects: [{ log: "lost the connection to greetd" }] };
    default:
      throw new Error(`login: unknown event ${JSON.stringify(event.type)}`);
  }
}
