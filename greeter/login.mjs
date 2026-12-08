// The login flow of docs/design.md section 4 ("登录流程") over greetd's IPC (greetd 0.10.3 greetd_ipc: a u32 length in native byte order, then JSON),
// as pure functions; Login.qml owns the connections, the password, the timers and the fades.

/** The longest greetd reply read; a longer length is a broken connection. */
export const MAX_REPLY_BYTES = 65536;
/** The most one connection may receive in all; more is a broken connection, so its buffer (which Quickshell never trims) stays bounded. */
export const MAX_CONNECTION_BYTES = 262144;
/** The longest request written: up to here padding keeps every byte of the length prefix below 0x80. */
export const MAX_REQUEST_BYTES = 0x7f7f;
/** The longest field text, in UTF-16 code units: at most 6 bytes each in JSON (\u00XX), so a response request stays under MAX_REQUEST_BYTES. */
export const MAX_ANSWER_LENGTH = 5000;
/** greetd's descriptions (greetd/src/context.rs, create_session) when a session is still being configured, or scheduled to start. */
export const ALREADY_CONFIGURING = "a session is already being configured";
export const ALREADY_SCHEDULED = "a session is already scheduled";

/** The UTF-8 bytes of text; throws URIError when text is not valid Unicode (a lone surrogate). */
export function utf8Bytes(text) {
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
 * its length is below 0x80. Throws for a string that is not valid Unicode, which Qt's JSON.stringify would drop silently, and
 * for a request over MAX_REQUEST_BYTES.
 */
export function encode(request) {
  for (const value of Object.values(request)) for (const text of [].concat(value)) if (typeof text === "string") utf8Bytes(text);
  let body = JSON.stringify(request);
  let length = utf8Bytes(body).length;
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
 * The whole greetd replies in bytes (a Uint8Array or Buffer of all a connection has received) from offset on: { replies, offset }
 * with offset past the last whole one. decode is utf8 of modules/ai-panel/utf8.mjs (strict UTF-8, null otherwise). Throws once the
 * connection has received over MAX_CONNECTION_BYTES, on a length over MAX_REPLY_BYTES, a body that is not UTF-8 or JSON, or JSON
 * that is not a greetd response.
 */
export function frames(bytes, offset, decode) {
  if (bytes.length > MAX_CONNECTION_BYTES) throw new Error(`login: the connection received ${bytes.length} bytes, over ${MAX_CONNECTION_BYTES}`);
  const replies = [];
  let at = offset;
  while (bytes.length - at >= 4) {
    const length = bytes[at] + bytes[at + 1] * 0x100 + bytes[at + 2] * 0x10000 + bytes[at + 3] * 0x1000000;
    if (length > MAX_REPLY_BYTES) throw new Error(`login: a greetd reply of ${length} bytes is over ${MAX_REPLY_BYTES}`);
    if (bytes.length - at - 4 < length) break;
    const text = decode(bytes.subarray(at + 4, at + 4 + length));
    if (text === null) throw new Error("login: a greetd reply that is not UTF-8");
    replies.push(response(JSON.parse(text)));
    at += 4 + length;
  }
  return { replies, offset: at };
}

/**
 * UI states: "submit" (可提交), "verifying" (验证中), "respond" (要求回应), "fading" (淡出中), "launching" (启动会话),
 * "returning" (fading back in, then "submit"), "unreachable" (连不上), "done" (greetd has the session; the greeter quits).
 * fade is the screen: "in", "toOut", "out" or "toIn"; "submit" only ever shows fully faded in.
 * link is the connection to greetd: "closed", "opening" or "open"; connection numbers each one, so events of an old one are told apart.
 * inflight is the one request whose reply is due ({ purpose, id, late }), null when none; a new request goes out only once it is answered.
 * Purposes: "check" (cancel_session, first on every connection, so greetd has no session left from an earlier one), "create",
 * "answer" (the submitted password), "ack" (a message that needs no answer), "respond" (the field's text in "respond"), "start",
 * "cleanup" (cancel after a failed attempt), "rebuild" (cancel before creating again after ALREADY_CONFIGURING), and "probe"
 * (create_session, to learn whether greetd scheduled a session whose start_session reply was lost) with "unprobe" (cancel after it).
 * attempt is this greeter's authentication, null once a final result ended it or its connection is gone: created (create_session
 * sent), answered (the password went to the first question), rebuilt. startUnknown: a start_session went out and its reply never came.
 */
export function initial(available) {
  return {
    available,
    ui: available ? "submit" : "unreachable",
    reason: available ? "" : "unavailable",
    hint: "",
    detail: "",
    fade: "in",
    link: "closed",
    connection: 0,
    inflight: null,
    requests: 0,
    attempt: null,
    startUnknown: false,
  };
}

/** What the deadline timer runs for: the connection being opened or the request in flight; "" when nothing has a deadline. A new key restarts it. */
export function deadlineKey(state) {
  if (state.ui === "done") return "";
  if (state.link === "opening") return `connection ${state.connection}`;
  if (state.inflight !== null) return `request ${state.inflight.id}${state.inflight.late ? " late" : ""}`;
  return "";
}

/** Whether the greeter, unreachable with no connection, tries greetd again on the retry timer. */
export function retrying(state) {
  return state.available && state.ui === "unreachable" && state.link === "closed";
}

const WIRE = {
  check: "cancel_session",
  cleanup: "cancel_session",
  rebuild: "cancel_session",
  unprobe: "cancel_session",
  create: "create_session",
  probe: "create_session",
  answer: "post_auth_message_response",
  ack: "post_auth_message_response",
  respond: "post_auth_message_response",
  start: "start_session",
};

/** The greetd request type a purpose writes. */
export function wire(purpose) {
  return WIRE[purpose];
}

// A copy of base with changes; Qt's JavaScript has no object spread.
function set(base, changes) {
  return Object.assign({}, base, changes);
}

const same = (state) => ({ state, effects: [] });
const then = (result, next) => {
  const after = next(result.state);
  return { state: after.state, effects: result.effects.concat(after.effects) };
};

function send(state, purpose, effects = []) {
  if (state.link !== "open" || state.inflight !== null) throw new Error(`login: ${purpose} with link ${state.link} and ${JSON.stringify(state.inflight)} in flight`);
  const id = state.requests + 1;
  return { state: set(state, { requests: id, inflight: { purpose, id, late: false } }), effects: effects.concat([{ send: purpose }]) };
}

// Moves to ui; "submit" is reached through "returning" until the screen has faded fully back in.
function show(state, ui, changes = {}) {
  const now = set(state, changes);
  if (ui === "fading") return { state: set(now, { ui, fade: "toOut" }), effects: ["fadeOut"] };
  if (ui === "launching" || ui === "done") return same(set(now, { ui }));
  const back = now.fade === "out" || now.fade === "toOut";
  const fade = back ? "toIn" : now.fade;
  return { state: set(now, { ui: ui === "submit" && fade !== "in" ? "returning" : ui, fade }), effects: back ? ["fadeIn"] : [] };
}

// Any end of the connection: whatever was in flight is lost, and a lost start_session leaves its outcome unknown.
function drop(state, reason, detail) {
  if (state.ui === "done") return same(state);
  const lost = set(state, {
    link: "closed",
    inflight: null,
    attempt: null,
    startUnknown: state.startUnknown || (state.inflight !== null && state.inflight.purpose === "start"),
  });
  const result = show(lost, "unreachable", { reason });
  return { state: result.state, effects: (state.link !== "closed" ? ["disconnect"] : []).concat([{ log: detail }], result.effects) };
}

// With no attempt and nothing in flight the connection is closed, so a connection only ever holds one attempt's replies.
function settle(result) {
  const { state } = result;
  if (state.link !== "open" || state.inflight !== null || state.attempt !== null || state.ui === "done") return result;
  return { state: set(state, { link: "closed" }), effects: result.effects.concat(["disconnect"]) };
}

function create(state) {
  return send(set(state, { attempt: set(state.attempt, { created: true }) }), "create");
}

function failed(state, hint, detail, effects) {
  return then(show(set(state, { attempt: null }), "submit", { reason: "", hint, detail }), (now) => send(now, "cleanup", effects));
}

// A reply to create, answer, ack or respond: greetd's next question, the end of authentication, or its failure.
function authenticated(state, reply, purpose) {
  const { attempt } = state;
  if (reply.type === "auth_message") {
    if (reply.auth_message_type === "info" || reply.auth_message_type === "error")
      return send(state, "ack", [{ log: `greetd ${reply.auth_message_type}: ${reply.auth_message}` }]);
    if (!attempt.answered) return send(set(state, { attempt: set(attempt, { answered: true }) }), "answer");
    const result = show(state, "respond", { reason: "" });
    return { state: result.state, effects: result.effects.concat(["clear"]) };
  }
  if (reply.type === "success") return show(state, "fading", { reason: "" });
  if (reply.error_type === "auth_error") return failed(state, "greeter.error.auth_failed", "", [{ log: `authentication failed: ${reply.description}` }, "clear", "shake"]);
  if (purpose === "create" && reply.description === ALREADY_CONFIGURING && !attempt.rebuilt)
    return send(set(state, { attempt: set(attempt, { rebuilt: true, answered: false }) }), "rebuild", [{ log: "greetd is still configuring a session; cancelling it and creating again" }]);
  return failed(state, "greeter.error.session_failed", reply.description, [{ log: `greetd error: ${reply.description}` }]);
}

function cancelled(state, reply, purpose) {
  if (reply.type === "auth_message") return drop(state, "protocol", "cancel_session got auth_message");
  // greetd's cancel takes the session before telling its worker to stop (context.rs, cancel), so an error leaves no session either.
  const effects = reply.type === "error" ? [{ log: `cancel_session: greetd dropped the session but reported: ${reply.description}` }] : [];
  const withLog = (result) => ({ state: result.state, effects: effects.concat(result.effects) });
  if (purpose === "check" && state.startUnknown) return withLog(send(state, "probe"));
  if (purpose === "rebuild" || (state.attempt !== null && !state.attempt.created)) return withLog(create(state));
  if (purpose === "unprobe") return withLog(show(set(state, { startUnknown: false }), "submit", { reason: "", hint: "", detail: "" }));
  if (purpose === "check" && state.ui === "unreachable") return withLog(show(state, "submit", { reason: "", hint: "", detail: "" }));
  return withLog(same(state));
}

function replied(state, reply) {
  const { purpose } = state.inflight;
  const now = set(state, { inflight: null });
  if (wire(purpose) === "cancel_session") return cancelled(now, reply, purpose);
  if (purpose === "probe") {
    if (reply.type === "error" && reply.description === ALREADY_SCHEDULED)
      return { state: set(now, { ui: "done", reason: "", startUnknown: false }), effects: [{ log: "greetd has the session scheduled whose start_session reply was lost" }, "remember", "quit"] };
    if (reply.type === "error" && reply.description === ALREADY_CONFIGURING) return drop(now, "protocol", "greetd is configuring a session right after cancel_session");
    // create_session checks scheduled before anything else can fail (context.rs, create_session), so any other reply means none.
    return send(now, "unprobe", [{ log: `greetd has no scheduled session (${reply.type === "error" ? reply.description : reply.type})` }]);
  }
  if (now.attempt === null) return drop(now, "protocol", `a ${reply.type} reply to ${purpose} with no attempt`);
  if (purpose === "start") {
    if (reply.type === "success") return { state: set(now, { ui: "done", reason: "", attempt: null }), effects: [{ log: "greetd took the session" }, "remember", "quit"] };
    if (reply.type !== "error") return drop(now, "protocol", `start_session got ${reply.type}`);
    const result = show(set(now, { attempt: null }), "submit", { reason: "", hint: "greeter.error.session_failed", detail: reply.description });
    return { state: result.state, effects: [{ log: `the session did not start: ${reply.description}` }].concat(result.effects) };
  }
  return authenticated(now, reply, purpose);
}

const ATTEMPT_REQUESTS = ["create", "answer", "ack", "respond", "start"];

/**
 * Events: start (once, at startup); submit (Enter or the button, with a non-empty field); connected { connection }; closed
 * { connection } (it ended or could not be made); reply { reply } (one of frames().replies); malformed { detail } (frames() threw);
 * unsendable { detail } (encode() threw for the request just sent); deadline (deadlineKey() held its value for the timeout);
 * retry (retrying() held for the retry interval); fadedOut and fadedIn (the fade animations ended).
 * Effects: connect, disconnect, { send: purpose } (write that request), fadeOut, fadeIn, clear (empty the field), shake,
 * remember (record the user as the last one), quit, and { log } entries, which never carry the password or the field's text.
 */
export function step(state, event) {
  const { attempt } = state;
  if (state.ui === "done") return same(state);
  switch (event.type) {
    case "start":
    case "retry":
      if (state.available && state.link === "closed" && (event.type === "start" || retrying(state))) {
        const connection = state.connection + 1;
        return { state: set(state, { link: "opening", connection }), effects: ["connect"] };
      }
      return same(state);
    case "submit":
      if (state.ui === "respond") return send(set(state, { ui: "verifying" }), "respond");
      if (state.ui !== "submit") return same(state);
      {
        const now = set(state, { ui: "verifying", hint: "", detail: "", attempt: { created: false, answered: false, rebuilt: false } });
        if (now.link === "closed") return { state: set(now, { link: "opening", connection: now.connection + 1 }), effects: ["connect"] };
        return same(now);
      }
    case "connected":
      if (state.link !== "opening" || event.connection !== state.connection) return same(state);
      return send(set(state, { link: "open" }), "check");
    case "closed":
      if (state.link === "closed" || event.connection !== state.connection) return same(state);
      return state.link === "opening" ? drop(state, "unavailable", "cannot connect to greetd") : drop(state, "disconnected", "the connection to greetd ended");
    case "reply":
      if (state.link !== "open") return same(state);
      if (state.inflight === null) return drop(state, "protocol", `a greetd reply nothing asked for: ${event.reply.type}`);
      return settle(replied(state, event.reply));
    case "malformed":
      if (state.link !== "open") return same(state);
      return drop(state, "protocol", `greetd sent what is not a reply: ${event.detail}`);
    case "unsendable":
      return drop(state, "protocol", `a request could not be written: ${event.detail}`);
    case "deadline":
      if (state.link === "opening") return drop(state, "timeout", "connecting to greetd timed out");
      if (state.inflight === null) return same(state);
      if (!state.inflight.late && attempt !== null && ATTEMPT_REQUESTS.includes(state.inflight.purpose)) {
        // The spec's timeout: unreachable without cancelling; the reply may still come within a second deadline.
        const late = set(state, { inflight: set(state.inflight, { late: true }) });
        const result = show(late, "unreachable", { reason: "timeout" });
        return { state: result.state, effects: [{ log: `no reply to ${wire(state.inflight.purpose)} in time` }].concat(result.effects) };
      }
      return drop(state, "timeout", `no reply to ${wire(state.inflight.purpose)} in time; closing the connection`);
    case "fadedOut":
      if (state.fade !== "toOut") return same(state);
      if (state.ui === "fading") return send(set(state, { fade: "out", ui: "launching" }), "start");
      return same(set(state, { fade: "out" }));
    case "fadedIn":
      if (state.fade !== "toIn") return same(state);
      return same(set(state, { fade: "in", ui: state.ui === "returning" ? "submit" : state.ui }));
    default:
      throw new Error(`login: unknown event ${JSON.stringify(event.type)}`);
  }
}
