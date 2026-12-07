// Pure helpers of the ai-panel: the curl request on stdin, the server-sent event lines, and how a finished transfer ends.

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

/** The curl config (read with `curl --config -`) for one streamed chat completion; key is "" for a local provider, so it never reaches the command line. */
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

/**
 * One line of an event stream: { done } for [DONE], { content, finished } for a chunk, { error } for an error event, null for any other line.
 * Surrounding whitespace is ignored: Quickshell 0.3.2's SplitParser passes the second newline of an event's blank line on as the start of the next line.
 * A data line that is not JSON throws.
 */
export function parseEventLine(line) {
  const text = line.trim();
  if (!text.startsWith("data:")) return null;
  const payload = text.slice(5).trim();
  if (payload === "[DONE]") return { done: true };
  const event = JSON.parse(payload);
  if (event.error) return { error: event.error.message ?? JSON.stringify(event.error) };
  const choice = event.choices?.[0];
  return { content: choice?.delta?.content ?? "", finished: (choice?.finish_reason ?? null) !== null };
}

/** How a finished transfer ends: { done: true } or { error: <strings key>, args }. status is 0 when curl reported none. */
export function outcome(exitCode, status, finished, detail, provider) {
  if (status >= 200 && status < 300) {
    return exitCode === 0 && finished ? { done: true } : { error: "ai.error.interrupted", args: {} };
  }
  if (status === 401 || status === 403) return { error: "ai.error.auth", args: { provider } };
  if (status > 0) return { error: "ai.error.http", args: { status: String(status) } };
  return { error: "ai.error.network", args: { detail } };
}

/** Replaces each {name} of template with args[name]. */
export function fill(template, args) {
  return template.replace(/\{([a-z]+)\}/g, (whole, name) => (name in args ? String(args[name]) : whole));
}
