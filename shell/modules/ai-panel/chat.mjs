// Pure helpers of the ai-panel: the curl request on stdin, reading curl's output (response headers, then server-sent events), and how a finished transfer ends.

/** A double-quoted string for a curl config file. */
function quote(value) {
  const escaped = value
    .replace(/\\/g, "\\\\")
    .replace(/"/g, '\\"')
    .replace(/\n/g, "\\n")
    .replace(/\r/g, "\\r")
    .replace(/\t/g, "\\t");
  return `"${escaped}"`;
}

/** The curl config (read with `curl --disable --config -`) for one streamed chat completion; key is "" for a local provider, so it never reaches the command line. */
export function curlConfig(provider, key, messages) {
  const body = JSON.stringify({ model: provider.model, stream: true, messages });
  const lines = [
    `url = ${quote(`${provider.endpoint.replace(/\/+$/, "")}/chat/completions`)}`,
    `header = ${quote("Content-Type: application/json")}`,
    `header = ${quote("Accept: text/event-stream")}`,
    `data-raw = ${quote(body)}`,
    "no-buffer",
    "silent",
    "show-error",
    // The response's header blocks come first on stdout, so its status is known before any of its body is read.
    "include",
    "suppress-connect-headers",
  ];
  if (key !== "") lines.push(`header = ${quote(`Authorization: Bearer ${key}`)}`);
  return `${lines.join("\n")}\n`;
}

const isObject = (value) => typeof value === "object" && value !== null && !Array.isArray(value);

/** One event's data: { done } for [DONE], { error } for an error event, { malformed } for anything that is not a chat completion chunk, else { content, finished }. */
function decode(data) {
  if (data === "[DONE]") return { done: true };
  let event;
  try {
    event = JSON.parse(data);
  } catch (_error) {
    return { malformed: true };
  }
  if (!isObject(event)) return { malformed: true };
  if (event.error !== undefined && event.error !== null) return { error: true };
  if (!Array.isArray(event.choices)) return { malformed: true };
  if (event.choices.length === 0) return { content: "", finished: false };
  const choice = event.choices[0];
  if (!isObject(choice)) return { malformed: true };
  const delta = choice.delta ?? {};
  const content = isObject(delta) ? (delta.content ?? "") : null;
  const reason = choice.finish_reason ?? null;
  if (typeof content !== "string" || (reason !== null && typeof reason !== "string")) return { malformed: true };
  return { content, finished: reason !== null };
}

const LF = 0x0a;
const CR = 0x0d;
const BOM = "\xef\xbb\xbf";

/** A reader of one transfer's stdout, for readStream: byte offsets into it, and the data values of the event not yet dispatched with their bytes. Limits are in bytes. */
export function newStream(receiveLimit, eventLimit) {
  return { receiveLimit, eventLimit, consumed: 0, scanned: 0, skipLF: false, phase: "head", status: 0, bom: false, data: [], size: 0, ended: false };
}

/** Whether bytes start with prefix, a string of characters below 256 compared byte for byte. */
function startsWith(bytes, prefix) {
  if (bytes.length < prefix.length) return false;
  for (let i = 0; i < prefix.length; i++) if (bytes[i] !== prefix.charCodeAt(i)) return false;
  return true;
}

/** One character per byte. A loop, as Qt's engine reads a typed array given to Function.prototype.apply as zeros. */
function latin1(bytes) {
  let text = "";
  for (let i = 0; i < bytes.length; i++) text += String.fromCharCode(bytes[i]);
  return text;
}

/** bytes as UTF-8, strictly, or null when they are not UTF-8. decodeURIComponent rejects every malformed sequence but an encoded surrogate (ED A0-BF), checked first. */
function utf8(bytes) {
  for (let i = 0; i + 1 < bytes.length; i++) if (bytes[i] === 0xed && bytes[i + 1] >= 0xa0) return null;
  try {
    return decodeURIComponent(escape(latin1(bytes)));
  } catch (error) {
    if (error instanceof URIError) return null;
    throw error;
  }
}

/** The bytes of a line's data value (what follows "data:" and one optional space); 0 for a line that is not, or not yet known to be, a data line. */
function dataBytes(line) {
  if (!startsWith(line, "data:")) return 0;
  return line.length - (line[5] === 0x20 ? 6 : 5);
}

/**
 * Reads what curl has written so far (all of it, each time, as an ArrayBuffer or Uint8Array) and returns what it completes, in order:
 * { status } once the final response's headers have ended (after any 1xx blocks), then, when that status is 2xx, one decoded event per server-sent event.
 * Lines end in CR, LF or CRLF; an event is dispatched only at the blank line that ends it, so an event cut off by the end of the stream is never read.
 * Only data values are decoded, as UTF-8, each as its line ends; headers and comments may hold any bytes. One byte order mark (EF BB BF) at the start of the body is dropped.
 * Fields other than data (event, id, retry, comments) are ignored.
 * Reading ends, and later calls return nothing, at the first of: a status that is not 2xx; { done }; { invalid } when a data line is not UTF-8; { overflow } when the bytes of
 * the event in progress's data values, those of its unfinished line included, pass eventLimit, or, after everything within receiveLimit bytes has been read, more bytes arrived.
 * So what is read depends only on the bytes received, never on how the reads were cut.
 */
export function readStream(stream, received) {
  if (stream.ended) return [];
  const all = received instanceof Uint8Array ? received : new Uint8Array(received);
  const bytes = all.length > stream.receiveLimit ? all.subarray(0, stream.receiveLimit) : all;
  const found = [];
  let start = stream.consumed;
  if (stream.skipLF && start < bytes.length) {
    stream.skipLF = false;
    if (bytes[start] === LF) start++;
  }
  for (let i = Math.max(stream.scanned, start); i < bytes.length; i++) {
    if (bytes[i] !== LF && bytes[i] !== CR) continue;
    const line = bytes.subarray(start, i);
    if (bytes[i] === CR) {
      if (i + 1 === bytes.length) stream.skipLF = true;
      else if (bytes[i + 1] === LF) i++;
    }
    start = i + 1;
    if (!readLine(stream, line, found)) {
      stream.ended = true;
      return found;
    }
  }
  stream.consumed = start;
  stream.scanned = bytes.length;
  const line = bytes.subarray(start);
  const over = stream.phase === "body" && stream.size + dataBytes(stream.bom && startsWith(line, BOM) ? line.subarray(3) : line) > stream.eventLimit;
  if (over || all.length > stream.receiveLimit) {
    found.push({ overflow: true });
    stream.ended = true;
  }
  return found;
}

/** Reads one complete line into found; false once reading has ended. */
function readLine(stream, complete, found) {
  let line = complete;
  if (stream.bom) {
    stream.bom = false;
    if (startsWith(line, BOM)) line = line.subarray(3);
  }
  if (stream.phase === "head") {
    if (startsWith(line, "HTTP/")) {
      stream.status = Number(latin1(line).split(" ")[1]) || 0;
    } else if (line.length === 0 && stream.status !== 0 && (stream.status < 100 || stream.status >= 200)) {
      stream.phase = stream.status >= 200 && stream.status < 300 ? "body" : "rejected";
      stream.bom = stream.phase === "body";
      found.push({ status: stream.status });
      if (stream.phase === "rejected") return false;
    }
  } else if (stream.phase === "body") {
    if (line.length === 0) {
      if (stream.data.length > 0) {
        const event = decode(stream.data.join("\n"));
        found.push(event);
        if (event.done) return false;
      }
      stream.data = [];
      stream.size = 0;
    } else if (line[0] !== 0x3a) {
      const colon = line.indexOf(0x3a);
      if ((colon === -1 ? line.length : colon) === 4 && startsWith(line, "data")) {
        stream.size += dataBytes(line);
        if (stream.size > stream.eventLimit) {
          found.push({ overflow: true });
          return false;
        }
        const value = colon === -1 ? line.subarray(4) : line.subarray(colon + 1);
        const text = utf8(value[0] === 0x20 ? value.subarray(1) : value);
        if (text === null) {
          found.push({ invalid: true });
          return false;
        }
        stream.data.push(text);
      }
    }
  }
  return true;
}

/** Why a request ends at event, one of readStream's: "status" (not 2xx), "overflow", "invalid", "malformed", "error", "done" or "finished"; null when it goes on. */
export function ending(event) {
  if (event.status !== undefined) return event.status >= 200 && event.status < 300 ? null : "status";
  for (const reason of ["overflow", "invalid", "malformed", "error", "done", "finished"]) if (event[reason]) return reason;
  return null;
}

/** How a transfer ends that has no stream result: { error: <strings key>, args }. status is 0 when no response arrived. */
export function outcome(status, detail, provider) {
  if (status >= 200 && status < 300) return { error: "ai.error.interrupted", args: {} };
  if (status === 401 || status === 403) return { error: "ai.error.auth", args: { provider } };
  if (status > 0) return { error: "ai.error.http", args: { status: String(status) } };
  return { error: "ai.error.network", args: { detail } };
}

/** Replaces each {name} of template with args[name]. */
export function fill(template, args) {
  return template.replace(/\{([a-z]+)\}/g, (whole, name) => (name in args ? String(args[name]) : whole));
}
