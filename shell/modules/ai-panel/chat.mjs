// Pure helpers of the ai-panel: what an elyd turn's end means to the panel, and filling a text's {name} slots.

/** A turn's end from elyd's Failed error (docs/elyd.md section 3): { stopped } for cancelled, else { error: <strings key>, args }; null for an error elyd does not name. */
export function outcome(error, provider) {
  if (error === "cancelled") return { stopped: true };
  const http = /^http (\d{3})$/.exec(error);
  if (http !== null) {
    if (http[1] === "401" || http[1] === "403") return { error: "ai.error.auth", args: { provider } };
    return { error: "ai.error.http", args: { status: http[1] } };
  }
  if (error === "network") return { error: "ai.error.network", args: { detail: "" } };
  if (error === "stream" || error === "interrupted") return { error: "ai.error.interrupted", args: {} };
  if (error === "failed") return { error: "ai.error.failed", args: {} };
  return null;
}

/** A turn elyd refused to start, by its error's name (ely-shell-bridge's refused): { error: <strings key>, args }. */
export function refusal(name) {
  if (name === "Denied") return { error: "ai.error.denied", args: {} };
  if (name === "unavailable") return { error: "ai.error.unavailable", args: {} };
  return { error: "ai.error.failed", args: {} };
}

/** Replaces each {name} of template with args[name]. */
export function fill(template, args) {
  return template.replace(/\{([a-z]+)\}/g, (whole, name) => (name in args ? String(args[name]) : whole));
}
