// The confirmation popup's state, apart from QML so tools/lib/ai-confirm.test.mjs can drive it (TASKS.md D63 (4)): the requests waiting, the first shown, and the last failed answer.

// Each kind of permission elyd lists (TASKS.md D63 (1)): its string key and the name of its one value, if any.
const KINDS = {
  "files.read": ["confirm.permission.files_read", "path"],
  "files.write": ["confirm.permission.files_write", "path"],
  programs: ["confirm.permission.programs", "name"],
  network: ["confirm.permission.network", null],
  "memory.read": ["confirm.permission.memory_read", "category"],
  "memory.write": ["confirm.permission.memory_write", "category"],
  "intents.read": ["confirm.permission.intents_read", null],
  "intents.write": ["confirm.permission.intents_write", null],
};

export function initial() {
  return { queue: [], error: null };
}

// Whether the popup has something to show: a request, or a failed answer during its hold.
export function shown(state) {
  return state.queue.length > 0 || state.error !== null;
}

// The request shown, null for none.
export function current(state) {
  return state.queue.length > 0 ? state.queue[0] : null;
}

// elyd asks {request, skill, kind, permissions, deadline}, deadline in ms after which elyd has refused it; it waits behind those asked before it.
export function ask(state, asked) {
  if (state.queue.some((item) => item.request === asked.request)) return state;
  return Object.assign({}, state, { queue: state.queue.concat([asked]) });
}

// Drops the requests elyd has refused by now, at ms: answering them could only fail.
export function due(state, now) {
  const left = state.queue.filter((item) => item.deadline > now);
  return left.length === state.queue.length ? state : Object.assign({}, state, { queue: left });
}

// The user answers request, the one shown when they started to, at now in ms; send says whether it goes to elyd: only while it is still shown and not past its deadline.
export function answer(state, request, now) {
  const live = due(state, now);
  const shown = current(live);
  if (shown === null || shown.request !== request) return { state: live, send: false };
  return { state: Object.assign({}, live, { queue: live.queue.slice(1) }), send: true };
}

// elyd took no answer for request: error is its name. The popup shows it until expire.
export function refused(state, request, error) {
  return Object.assign({}, state, { error: { request, error } });
}

// The hold of error is over; a later failure stays.
export function expire(state, error) {
  return state.error === error ? Object.assign({}, state, { error: null }) : state;
}

// elyd left the bus or the bridge ended: elyd ends every request it asked as refused.
export function lost(state) {
  return Object.assign({}, state, { queue: [] });
}

// One listed permission as {key, values} for its string, or null for a kind elyd does not list.
export function entry(permission) {
  const at = permission.indexOf(":");
  const kind = at < 0 ? permission : permission.slice(0, at);
  const found = KINDS[kind];
  if (found === undefined || (found[1] === null) !== (at < 0)) return null;
  return { key: found[0], values: found[1] === null ? {} : { [found[1]]: permission.slice(at + 1) } };
}
