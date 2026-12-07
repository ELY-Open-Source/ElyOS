// Pure helpers of the ai-panel: the curl request on stdin, the server-sent event stream, and how a finished transfer ends.

/** Marks the line curl's write-out puts on stderr with the HTTP status of the transfer. */
export const STATUS_MARKER = "ely-http-status ";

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
    `write-out = ${quote(`%{stderr}\n${STATUS_MARKER}%{http_code}\n`)}`,
  ];
  if (key !== "") lines.push(`header = ${quote(`Authorization: Bearer ${key}`)}`);
  return `${lines.join("\n")}\n`;
}

/** One event's data: { done } for [DONE], { error } for an error event, { malformed } for data that is not JSON, else { content, finished }. */
function decode(data) {
  if (data === "[DONE]") return { done: true };
  let event;
  try {
    event = JSON.parse(data);
  } catch (_error) {
    return { malformed: true };
  }
  if (event.error) return { error: true };
  const choice = event.choices?.[0];
  return { content: choice?.delta?.content ?? "", finished: (choice?.finish_reason ?? null) !== null };
}

/**
 * One server-sent event, as SplitParser hands it over with splitMarker "\n\n": its data lines joined with "\n", decoded; null when it has no data line.
 * Fields other than data (event, id, comments) are ignored.
 */
export function parseEvent(block) {
  const data = block
    .split("\n")
    .map((field) => field.replace(/\r$/, ""))
    .filter((field) => field.startsWith("data:"))
    .map((field) => field.slice(5).replace(/^ /, ""));
  return data.length === 0 ? null : decode(data.join("\n"));
}

/** How a transfer that exited before the stream's end marker ends: { error: <strings key>, args }. status is 0 when curl reported none. */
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
