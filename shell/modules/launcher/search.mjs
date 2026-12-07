// Launcher input rules of docs/design.md sections 2.3 and 8: the "ask AI" prefix, and app matching and ordering.

const PREFIXES = ["?", "？"];

/** Whether query starts with an ask-AI prefix, and the text it would send: without prefix and outer whitespace in prefix mode, the whole input otherwise. */
export function parse(query) {
  const prefixed = PREFIXES.some((prefix) => query.startsWith(prefix));
  return { prefixed, text: prefixed ? query.slice(1).trim() : query };
}

function executable(command) {
  if (command.length === 0) return "";
  const program = command[0];
  return program.slice(program.lastIndexOf("/") + 1);
}

function fields(app) {
  return [app.name, app.genericName, executable(app.command), ...app.keywords];
}

/** Apps whose name, GenericName, Keywords or executable contain query (case-insensitive), name-prefix matches first, then by name. */
export function matches(apps, query) {
  const needle = query.trim().toLowerCase();
  const startsWithNeedle = (app) => app.name.toLowerCase().startsWith(needle);
  return apps
    .filter((app) => fields(app).some((field) => field.toLowerCase().includes(needle)))
    .sort((a, b) => Number(startsWithNeedle(b)) - Number(startsWithNeedle(a)) || a.name.localeCompare(b.name));
}
