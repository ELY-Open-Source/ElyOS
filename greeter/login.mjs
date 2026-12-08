// The login flow of docs/design.md section 4 ("登录流程") over greetd's IPC (greetd 0.10.3 greetd_ipc: a u32 length in native byte order, then JSON),
// as pure functions; Login.qml owns the socket, the password and the timers.

/** The longest greetd reply read; a longer length is a broken connection. */
export const MAX_REPLY_BYTES = 65536;
/** The longest request written: up to here padding keeps every byte of the length prefix below 0x80. */
export const MAX_REQUEST_BYTES = 0x7f7f;
/** greetd's description when a session is still being configured (greetd/src/context.rs, create_session). */
export const ALREADY_CONFIGURING = "a session is already being configured";

/** The UTF-8 bytes of text; throws URIError when text is not valid Unicode (a lone surrogate). */
export function utf8(text) {
  const escaped = encodeURIComponent(text);
  const bytes = [];
  for (let i = 0; i < escaped.length; i++) {
    if (escaped[i] === "%") {
      bytes.push(parseInt(escaped.slice(i + 1, i + 3), 16));
      i += 2;
    } else {
      bytes.push(escaped.charCodeAt(i));
    }
  }
  return bytes;
}

/**
 * A greetd request as the string to give Quickshell's Socket.write, which sends its UTF-8: the length prefix goes out as four
 * characters below 0x80 (one byte each), so the JSON is padded with spaces, which greetd's serde_json skips, until every byte of
 * its length is below 0x80. Throws for a string that is not valid Unicode, which Qt's JSON.stringify would drop silently.
 */
export function encode(request) {
  for (const value of Object.values(request)) for (const text of [].concat(value)) if (typeof text === "string") utf8(text);
  let body = JSON.stringify(request);
  let length = utf8(body).length;
  while ((length & 0x80808080) !== 0) {
    body += " ";
    length += 1;
  }
  if (length > MAX_REQUEST_BYTES) throw new Error(`login: a ${request.type} request of ${length} bytes is over ${MAX_REQUEST_BYTES}`);
  return String.fromCharCode(length & 0xff, (length >>> 8) & 0xff, (length >>> 16) & 0xff, length >>> 24) + body;
}

function response(value) {
  const fail = () => {
    throw new Error(`login: not a greetd response: ${JSON.stringify(value)}`);
  };
  if (value === null || typeof value !== "object") fail();
  switch (value.type) {
    case "success":
      return { type: "success" };
    case "error":
      if (!["auth_error", "error"].includes(value.error_type) || typeof value.description !== "string") fail();
      return { type: "error", error_type: value.error_type, description: value.description };
    case "auth_message":
      if (!["visible", "secret", "info", "error"].includes(value.auth_message_type) || typeof value.auth_message !== "string") fail();
      return { type: "auth_message", auth_message_type: value.auth_message_type, auth_message: value.auth_message };
    default:
      return fail();
  }
}

/**
 * The whole greetd replies in bytes (indexable numbers 0–255, all a connection has received) from offset on:
 * { replies, offset } with offset past the last whole one. Throws on a length over MAX_REPLY_BYTES, a body that is not UTF-8
 * or JSON, or JSON that is not a greetd response.
 */
export function frames(bytes, offset) {
  const replies = [];
  let at = offset;
  while (bytes.length - at >= 4) {
    const length = bytes[at] + bytes[at + 1] * 0x100 + bytes[at + 2] * 0x10000 + bytes[at + 3] * 0x1000000;
    if (length > MAX_REPLY_BYTES) throw new Error(`login: a greetd reply of ${length} bytes is over ${MAX_REPLY_BYTES}`);
    if (bytes.length - at - 4 < length) break;
    let escaped = "";
    for (let i = at + 4; i < at + 4 + length; i++) escaped += (bytes[i] < 16 ? "%0" : "%") + bytes[i].toString(16);
    replies.push(response(JSON.parse(decodeURIComponent(escaped))));
    at += 4 + length;
  }
  return { replies, offset: at };
}

/**
 * UI states: "submit" (可提交), "verifying" (验证中), "respond" (要求回应), "fading" (淡出中), "launching" (启动会话),
 * "returning" (fading back in after a failed session start, then "submit"), "unreachable" (连不上), "done" (greetd took the session).
 * link is the connection to greetd: "closed", "opening", "open" or "closing" (closed by the greeter, its end not yet reported).
 * sent lists the requests whose replies are due, oldest first, by purpose: "cancel" (first on every connection, so greetd has
 * no session left from an earlier one), "create", "answer" (the submitted password), "ack" (a message that needs no answer),
 * "respond" (the field's text in "respond"), "cleanup" (cancel after a failed attempt), "rebuild" (cancel before creating again)
 * and "start". attempt is the authentication greetd may still be running for this greeter, null once a final result ended it
 * or its connection is gone: answered (the password went to the first question), rebuilt (created again after ALREADY_CONFIGURING).
 */
export function initial(available) {
  return {
    available,
    ui: available ? "submit" : "unreachable",
    reason: available ? "" : "unavailable",
    hint: "",
    detail: "",
    link: "closed",
    sent: [],
    attempt: null,
  };
}

/** Whether the greeter is faded out to color.wallpaper.base in this UI state. */
export function faded(ui) {
  return ui === "fading" || ui === "launching" || ui === "done";
}

/** Whether the timeout runs: an attempt waits for its result, or a connection for its opening or a cancel_session for its reply. */
export function waiting(state) {
  if (state.ui === "verifying" || state.ui === "launching") return true;
  return state.attempt === null && state.ui !== "done" && (state.link === "opening" || (state.link === "open" && state.sent.length > 0));
}

/** Whether the greeter, unreachable with no attempt left and no connection, should try to connect again. */
export function retrying(state) {
  return state.available && state.ui === "unreachable" && state.attempt === null && state.link === "closed";
}

// A copy of base with changes; Qt's JavaScript has no object spread.
function set(base, changes) {
  return Object.assign({}, base, changes);
}

const same = (state) => ({ state, effects: [] });

function send(state, effects, ...purposes) {
  return {
    state: set(state, { sent: state.sent.concat(purposes) }),
    effects: effects.concat(purposes.map((purpose) => ({ send: purpose }))),
  };
}

// With nothing due and no attempt, the connection is closed, so a connection's buffer only ever holds one attempt's replies.
function settle(result) {
  const { state } = result;
  if (state.link !== "open" || state.sent.length > 0 || state.attempt !== null || state.ui === "done") return result;
  return { state: set(state, { link: "closing" }), effects: result.effects.concat(["disconnect"]) };
}

function fault(state, detail, reason) {
  if (state.ui === "done") return same(state);
  const ui = "unreachable";
  // A connection still opening is closed once it opens: Qt reports no end for a connect it aborts.
  const closing = state.link === "open" || state.link === "opening";
  return {
    state: set(state, { ui, reason, link: closing ? "closing" : state.link, sent: [], attempt: null }),
    effects: (state.link === "open" ? ["disconnect"] : []).concat([{ log: detail }]),
  };
}

function failed(state, hint, detail, effects) {
  return send(set(state, { ui: "submit", reason: "", hint, detail, attempt: null }), effects, "cleanup");
}

// A reply to create, answer, ack or respond: greetd's next question, the end of authentication, or its failure.
function authenticated(state, reply, purpose) {
  const { attempt } = state;
  if (reply.type === "auth_message") {
    if (reply.auth_message_type === "info" || reply.auth_message_type === "error")
      return send(state, [{ log: `greetd ${reply.auth_message_type}: ${reply.auth_message}` }], "ack");
    if (!attempt.answered) return send(set(state, { attempt: set(attempt, { answered: true }) }), [], "answer");
    return { state: set(state, { ui: "respond", reason: "" }), effects: ["clear"] };
  }
  if (reply.type === "success") return same(set(state, { ui: "fading", reason: "" }));
  if (reply.error_type === "auth_error") return failed(state, "greeter.error.auth_failed", "", [{ log: `authentication failed: ${reply.description}` }, "clear", "shake"]);
  if (purpose === "create" && reply.description === ALREADY_CONFIGURING && !attempt.rebuilt)
    return send(set(state, { attempt: { answered: false, rebuilt: true } }), [{ log: "greetd is still configuring a session; cancelling it and creating again" }], "rebuild", "create");
  return failed(state, "greeter.error.session_failed", reply.description, [{ log: `greetd error: ${reply.description}` }]);
}

function replied(state, reply) {
  if (state.sent.length === 0) return fault(state, `a greetd reply nothing asked for: ${reply.type}`, "protocol");
  const purpose = state.sent[0];
  const now = set(state, { sent: state.sent.slice(1) });
  if (purpose === "cancel" || purpose === "cleanup" || purpose === "rebuild") {
    if (reply.type === "auth_message") return fault(now, "cancel_session got auth_message", "protocol");
    // greetd's cancel takes the session before telling its worker to stop (context.rs, cancel), so an error leaves no session either.
    const effects = reply.type === "error" ? [{ log: `cancel_session: greetd dropped the session but reported: ${reply.description}` }] : [];
    if (purpose === "cancel" && now.attempt === null && now.ui === "unreachable") return { state: set(now, { ui: "submit", reason: "", hint: "", detail: "" }), effects };
    return { state: now, effects };
  }
  if (now.attempt === null) return fault(now, `a ${reply.type} reply to ${purpose} with no attempt`, "protocol");
  if (purpose === "start") {
    if (reply.type === "success") return { state: set(now, { ui: "done", reason: "", attempt: null }), effects: [{ log: "greetd took the session" }, "remember", "quit"] };
    if (reply.type !== "error") return fault(now, `start_session got ${reply.type}`, "protocol");
    const ui = now.ui === "launching" ? "returning" : "submit";
    return { state: set(now, { ui, reason: "", hint: "greeter.error.session_failed", detail: reply.description, attempt: null }), effects: [{ log: `the session did not start: ${reply.description}` }] };
  }
  return authenticated(now, reply, purpose);
}

/**
 * Events: start (once, at startup); submit (Enter or the button, with a non-empty field); connected; closed (the connection
 * ended or could not be made); reply { reply } (one of frames().replies); malformed { detail } (frames() threw); fadedOut and
 * fadedIn (the fade animations ended); timeout (waiting() held for the timeout); retry (retrying() held for the retry interval).
 * Effects: connect, disconnect, { send: purpose } (write that request), clear (empty the field), shake, remember (record the
 * user as the last one), quit, and { log } entries, which never carry the password or the field's text.
 */
export function step(state, event) {
  const { attempt } = state;
  switch (event.type) {
    case "start":
    case "retry":
      if (state.available && state.link === "closed" && attempt === null && (event.type === "start" || retrying(state)))
        return { state: set(state, { link: "opening" }), effects: ["connect"] };
      return same(state);
    case "submit":
      if (state.ui === "respond") return send(set(state, { ui: "verifying" }), [], "respond");
      if (state.ui !== "submit") return same(state);
      {
        const now = set(state, { ui: "verifying", hint: "", detail: "", attempt: { answered: false, rebuilt: false } });
        if (now.link === "open") return send(now, [], "create");
        if (now.link === "closed") return { state: set(now, { link: "opening" }), effects: ["connect"] };
        return same(now);
      }
    case "connected":
      if (state.link === "closing") return { state, effects: ["disconnect"] };
      if (state.link !== "opening") return same(state);
      return settle(send(set(state, { link: "open" }), [], ...(attempt === null ? ["cancel"] : ["cancel", "create"])));
    case "closed":
      if (state.link === "closed") return same(state);
      if (state.link === "closing") {
        const now = set(state, { link: "closed" });
        if (attempt !== null) return { state: set(now, { link: "opening" }), effects: ["connect"] };
        return same(now);
      }
      return fault(set(state, { link: "closed" }), state.link === "opening" ? "cannot connect to greetd" : "the connection to greetd ended", state.link === "opening" ? "unavailable" : "disconnected");
    case "reply":
      if (state.link !== "open") return same(state);
      return settle(replied(state, event.reply));
    case "malformed":
      return fault(state, `greetd sent what is not a reply: ${event.detail}`, "protocol");
    case "fadedOut":
      if (state.ui === "fading") return send(set(state, { ui: "launching" }), [], "start");
      return same(state);
    case "fadedIn":
      if (state.ui === "returning") return same(set(state, { ui: "submit" }));
      return same(state);
    case "timeout":
      if (state.ui === "verifying" || state.ui === "launching")
        return { state: set(state, { ui: "unreachable", reason: "timeout" }), effects: [{ log: "no result from greetd in time" }] };
      if (waiting(state)) return fault(state, state.link === "opening" ? "connecting to greetd timed out" : "no reply to cancel_session in time", "timeout");
      return same(state);
    default:
      throw new Error(`login: unknown event ${JSON.stringify(event.type)}`);
  }
}
