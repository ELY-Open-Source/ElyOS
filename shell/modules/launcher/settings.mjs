// The system options the launcher's settings change (docs/design.md section 8, TASKS.md D95), the texts of their values, and how a change goes on with what ely-settings-bridge tells.

/** Each option by the id its value has in /etc/ely/settings.json: its text key, its icon and where it lies below ely in ely-settings.json (docs/elyd.md section 6). */
export const OPTIONS = [
  { id: "idle_lock", label: "settings.idle_lock.label", glyph: "lock_clock", path: ["desktop", "lock", "idleSeconds"] },
  { id: "auto_login", label: "settings.auto_login.label", glyph: "login", path: ["desktop", "autoLogin", "user"] },
  { id: "apps_theme", label: "settings.apps_theme.label", glyph: "palette", path: ["desktop", "appsTheme", "enable"] },
  { id: "font", label: "settings.font.label", glyph: "text_fields", path: ["desktop", "font"] },
  { id: "weather_place", label: "settings.weather.label", glyph: "location_on", path: ["desktop", "weather", "location"] },
];

/** The values the option with this id can be given, for owner, the user the system belongs to; weather_place takes any place found (Places.qml). */
export function choices(id, owner) {
  return { idle_lock: [300, 600, 1800, null], auto_login: [owner, null], apps_theme: [true, false], font: [null, "Noto Sans CJK SC", "LXGW WenKai"] }[id];
}

/** Whether two values of an option are the same; a place's are objects. */
export function same(a, b) {
  if (a === null || b === null || typeof a !== "object" || typeof b !== "object") return a === b;
  return ["latitude", "longitude", "name"].every((key) => a[key] === b[key]);
}

/** The text key of the option's value and the values of its variables, or its text when it is a name; a place's says where it is when beside, the value it is shown with, is another of its name. */
export function valueText(id, value, beside = null) {
  if (id === "font") return value === null ? { key: "settings.font.default", values: {} } : { text: value };
  if (id === "weather_place") {
    if (value === null) return { key: "settings.weather.none", values: {} };
    return { text: beside !== null && beside.name === value.name && !same(value, beside) ? `${value.name} · ${value.latitude}, ${value.longitude}` : value.name };
  }
  if (id === "idle_lock") {
    if (value === null) return { key: "settings.idle_lock.never", values: {} };
    if (value % 60 !== 0) return { key: "settings.idle_lock.other", values: {} };
    return { key: "settings.idle_lock.minutes", values: { minutes: value / 60 } };
  }
  return { key: value === null || value === false ? "settings.value.off" : "settings.value.on", values: {} };
}

/** The text key for a call the channel refused with this error; asked is whether it was Apply. */
export function refusalKey(error, asked) {
  if (error === "busy") return "settings.error.busy";
  if (error === "unreachable") return "settings.error.unreachable";
  // Apply finds the proposal invalid once the system's settings have changed under it.
  return asked && error === "invalid" ? "settings.error.stale" : "settings.error.refused";
}

/**
 * A change just chosen: its option, from and to, its proposal's id (0 before it has one), its closure and count of changed packages once built, and its stage:
 * "preparing"; "ready" to be applied; "asking" for the password, "severed" when the channel was gone meanwhile; "applying"; "discarding", from the stage kept; "refused", which can only be thrown away; "applied" and "failed", its ends.
 * error is null or the text key and values of what went wrong; withdrawn is whether the user took a request for a password back while it was asking; unheard is whether it is refused, or being thrown away from there, only because its build's result may not come; late is the closure and packages of a build told while it was being thrown away, null without one.
 */
export function chosen(option, from, to) {
  return { option, from, to, id: 0, closure: "", packages: 0, stage: "preparing", kept: "", error: null, withdrawn: false, unheard: false, late: null };
}

function step(change, stage, error = null, more = {}) {
  return Object.assign({}, change, { stage, error, withdrawn: false, unheard: false }, more);
}

/** The change back at the stage it was to be thrown away from, built should that have been told meanwhile. */
function back(change, error) {
  return step(change, change.kept, error, Object.assign({ unheard: change.unheard, late: null }, change.late));
}

/** Whether value is a JSON object. */
function isObject(value) {
  return value !== null && typeof value === "object" && !Array.isArray(value);
}

/** Whether two JSON values are the same, whatever the order of their objects' keys. */
function equal(a, b) {
  if (a === null || b === null || typeof a !== "object" || typeof b !== "object") return a === b;
  const keys = Object.keys(a);
  const others = Object.keys(b);
  return Array.isArray(a) === Array.isArray(b) && keys.length === others.length && keys.every((key) => others.includes(key) && equal(a[key], b[key]));
}

/** Whether value is a place as places.mjs reads one: a name and coordinates to 2 decimals. */
function isPlace(value) {
  if (!isObject(value) || Object.keys(value).sort().join() !== "latitude,longitude,name") return false;
  return [value.latitude, value.longitude].every((degrees) => typeof degrees === "number" && Math.round(degrees * 100) / 100 === degrees) && typeof value.name === "string" && value.name.trim() !== "";
}

/** Whether the settings can give the option with this id the value, for owner. */
function offered(id, value, owner) {
  return id === "weather_place" ? value === null || isPlace(value) : choices(id, owner).includes(value);
}

/** The JSON pointer to the first count of names. */
function pointer(names, count) {
  return names.slice(0, count).map((name) => `/${name}`).join("");
}

/** The patch ely-settings-bridge writes to set the option at names to value where only the first depth of them are there, the last of these holding held. */
function written(names, value, depth, held) {
  const add = { op: "add", path: pointer(names, depth + 1), value: names.slice(depth + 1).reduceRight((inner, name) => ({ [name]: inner }), value) };
  return depth === names.length - 1 ? [add] : [{ op: "test", path: pointer(names, depth), value: held }, add];
}

/** The change of a proposal found open, by its patch: it can be thrown away, and applied should it still be built. null when the patch is not just what ely-settings-bridge writes to give an option a value the settings offer owner, as the change would not tell all it does; values are the options' now. */
export function adopted(proposal, values, owner) {
  const patch = proposal.patch;
  if (patch.length === 0) return null;
  const add = patch[patch.length - 1];
  const held = patch[0].value;
  for (const option of OPTIONS) {
    const names = ["ely", ...option.path];
    const depth = names.findIndex((_name, index) => add.path === pointer(names, index + 1));
    if (depth === -1) continue;
    const to = names.slice(depth + 1).reduce((inner, name) => inner?.[name], add.value);
    if (!offered(option.id, to, owner) || !equal(patch, written(names, to, depth, held))) continue;
    if (depth < names.length - 1 && (!isObject(held) || names[depth] in held)) continue;
    const change = next(chosen(option.id, values[option.id], to), { proposed: { id: proposal.id, from: values[option.id] } });
    return change.stage === "refused" ? change : step(change, "refused", null, { unheard: true });
  }
  return null;
}

/** Whether the change has ended: its proposal is not open and another change can be chosen. */
export function ended(change) {
  return change.stage === "applied" || change.stage === "failed";
}

/**
 * What the change becomes, itself when nothing, null once its proposal is no longer there. message has one key, its kind:
 * - the user's: apply, discard, and withdraw for a request for a password taken back;
 * - the channel's signals, which tell of the proposal itself: built, applied, failed, rejected;
 * - the bridge's answers, which end only the call they answer: proposed (from is the option's value then), refused, applying, applyRefused, rejectRefused;
 * - lost and exited, the channel or the bridge gone: a result awaited may not come. The bridge still answers a call under way when only the channel is gone.
 */
export function next(change, message) {
  if (ended(change)) return change;
  const [kind, told] = Object.entries(message)[0];
  const { stage } = change;
  const asking = stage === "asking" || stage === "severed";
  const unreachable = { key: "settings.error.unreachable", values: {} };
  switch (kind) {
    case "apply":
      return stage === "ready" ? step(change, "asking") : change;
    case "discard":
      return stage === "ready" || stage === "refused" ? step(change, "discarding", null, { kept: stage, unheard: change.unheard }) : change;
    case "withdraw":
      return asking ? Object.assign({}, change, { withdrawn: true }) : change;
    case "proposed":
      if (stage !== "preparing" || change.id !== 0) return change;
      if (same(told.from, change.to)) return step(change, "refused", { key: "settings.error.stale", values: {} }, { id: told.id, from: told.from });
      return Object.assign({}, change, { id: told.id, from: told.from });
    case "exited":
    case "lost":
      if (kind === "exited" && asking) return step(change, "ready", unreachable);
      if (kind === "exited" && stage === "discarding") return back(change, unreachable);
      if (kind === "exited" && stage === "preparing" && change.id === 0) return step(change, "failed", unreachable);
      if (stage === "asking") return step(change, "severed", null, { withdrawn: change.withdrawn });
      if (stage === "applying") return step(change, "refused", unreachable);
      if (stage === "preparing" && change.id !== 0) return step(change, "refused", unreachable, { unheard: true });
      return change;
  }
  if ((told.id ?? 0) !== change.id) return change;
  const refusal = { key: refusalKey(told.error, kind === "applyRefused"), values: told };
  switch (kind) {
    case "refused":
      return stage === "preparing" ? step(change, change.id === 0 ? "failed" : "refused", refusal) : change;
    case "built":
      // Told while it cannot be thrown away yet: it is ready should it stay.
      if (stage === "discarding" && change.unheard) return Object.assign({}, change, { kept: "ready", unheard: false, late: { closure: told.closure, packages: told.packages } });
      return stage === "preparing" || change.unheard ? step(change, "ready", null, { closure: told.closure, packages: told.packages }) : change;
    case "applying":
      if (stage === "severed") return step(change, "refused", unreachable);
      return stage === "asking" ? step(change, "applying") : change;
    case "applyRefused":
      if (!asking) return change;
      if (told.error === "invalid") return step(change, "refused", refusal);
      return step(change, "ready", told.error === "denied" && change.withdrawn ? null : refusal);
    case "rejectRefused":
      if (stage !== "discarding") return change;
      return told.error === "invalid" ? null : back(change, refusal);
    case "rejected":
      return null;
    case "applied":
      return step(change, "applied");
    case "failed":
      return step(change, "failed", { key: change.closure === "" && change.late === null ? "settings.error.prepare_failed" : "settings.error.apply_failed", values: told });
    default:
      throw new Error(`ely-settings-bridge told ${kind}`);
  }
}

/** The text key of the desktop notification for what the change before has become, null when that is no news. */
export function news(before, after) {
  if (after.stage === before.stage) return null;
  if (after.stage === "applied") return "settings.notify.applied";
  if (after.stage === "failed" || (after.stage === "refused" && before.stage !== "discarding")) return "settings.notify.failed";
  return after.stage === "ready" && after.closure !== before.closure ? "settings.notify.ready" : null;
}
