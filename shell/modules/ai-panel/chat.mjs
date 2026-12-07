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

/** A reader of one transfer's stdout, for readStream: it keeps no text but the data values of the event not yet dispatched. Limits are in bytes. */
export function newStream(receiveLimit, eventLimit) {
  return { receiveLimit, eventLimit, consumed: 0, consumedBytes: 0, skipLF: false, phase: "head", status: 0, bom: false, data: [], size: 0 };
}

/** The length of text in UTF-8. */
function utf8Length(text) {
  let bytes = 0;
  for (let i = 0; i < text.length; i++) {
    const code = text.charCodeAt(i);
    if (code < 0x80) bytes += 1;
    else if (code < 0x800) bytes += 2;
    else if (code >= 0xd800 && code < 0xdc00 && i + 1 < text.length) {
      bytes += 4;
      i++;
    } else bytes += 3;
  }
  return bytes;
}

/** The bytes of a line's data value (what follows "data:" and one optional space), given the line's own bytes; 0 for a line that is not, or not yet known to be, a data line. */
function dataBytes(line, lineBytes) {
  if (!line.startsWith("data:")) return 0;
  return lineBytes - (line[5] === " " ? 6 : 5);
}

/**
 * Reads what curl has written so far (all of it, each time, as text and its count of bytes; only complete lines are read, so a character split between reads is never decoded)
 * and returns what it completes, in order:
 * { status } once the final response's headers have ended (after any 1xx blocks), then, when that status is 2xx, one decoded event per server-sent event.
 * Lines end in CR, LF or CRLF; an event is dispatched only at the blank line that ends it, so an event cut off by the end of the stream is never read.
 * The body of a response that is not 2xx is not read. One byte order mark at the start of the body is dropped. Fields other than data (event, id, retry, comments) are ignored.
 * { overflow } ends the list when the bytes received pass receiveLimit, or the bytes of the event in progress's data values, those of its unfinished line included, pass eventLimit;
 * the unfinished line's bytes come from bytes, so a character cut at the end counts the bytes that have arrived, and the result does not depend on how the reads are cut.
 */
export function readStream(stream, received, bytes) {
  if (bytes > stream.receiveLimit) return [{ overflow: true }];
  const end = Math.max(received.lastIndexOf("\n"), received.lastIndexOf("\r")) + 1;
  const found = [];
  if (end > stream.consumed) {
    const complete = received.slice(stream.consumed, end);
    if (!readLines(stream, complete, found)) return found;
    stream.consumed = end;
    stream.consumedBytes += utf8Length(complete);
  }
  if (stream.phase !== "body") return found;
  let line = received.slice(stream.consumed);
  let lineBytes = bytes - stream.consumedBytes;
  if (stream.bom && line.startsWith("\ufeff")) {
    line = line.slice(1);
    lineBytes -= 3;
  }
  if (stream.size + dataBytes(line, lineBytes) > stream.eventLimit) found.push({ overflow: true });
  return found;
}

/** Reads complete lines into found; false once the event in progress has passed the event limit. */
function readLines(stream, complete, found) {
  let text = complete;
  if (stream.skipLF && text.startsWith("\n")) text = text.slice(1);
  stream.skipLF = text.endsWith("\r");
  const lines = text.split(/\r\n|\r|\n/);
  lines.pop();
  for (let line of lines) {
    if (stream.bom) {
      stream.bom = false;
      line = line.replace(/^﻿/, "");
    }
    if (stream.phase === "head") {
      if (line.startsWith("HTTP/")) {
        stream.status = Number(line.split(" ")[1]) || 0;
      } else if (line === "" && stream.status !== 0 && (stream.status < 100 || stream.status >= 200)) {
        stream.phase = stream.status >= 200 && stream.status < 300 ? "body" : "rejected";
        stream.bom = stream.phase === "body";
        found.push({ status: stream.status });
      }
    } else if (stream.phase === "body") {
      if (line === "") {
        if (stream.data.length > 0) found.push(decode(stream.data.join("\n")));
        stream.data = [];
        stream.size = 0;
      } else if (!line.startsWith(":")) {
        const colon = line.indexOf(":");
        const name = colon === -1 ? line : line.slice(0, colon);
        if (name === "data") {
          const value = colon === -1 ? "" : line.slice(colon + 1).replace(/^ /, "");
          stream.size += dataBytes(line, utf8Length(line));
          if (stream.size > stream.eventLimit) {
            found.push({ overflow: true });
            return false;
          }
          stream.data.push(value);
        }
      }
    }
  }
  return true;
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
