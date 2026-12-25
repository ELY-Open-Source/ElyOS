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
 * error is null or the text key and values of what went wrong; withdrawn is whether the user took a request for a password back while it was asking; unheard is whether it is refused only because its build's result may not come.
 */
export function chosen(option, from, to) {
  return { option, from, to, id: 0, closure: "", packages: 0, stage: "preparing", kept: "", error: null, withdrawn: false, unheard: false };
}

function step(change, stage, error = null, more = {}) {
  return Object.assign({}, change, { stage, error, withdrawn: false, unheard: false }, more);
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
      return stage === "ready" || stage === "refused" ? step(change, "discarding", null, { kept: stage }) : change;
    case "withdraw":
      return asking ? Object.assign({}, change, { withdrawn: true }) : change;
    case "proposed":
      if (stage !== "preparing" || change.id !== 0) return change;
      if (same(told.from, change.to)) return step(change, "refused", { key: "settings.error.stale", values: {} }, { id: told.id, from: told.from });
      return Object.assign({}, change, { id: told.id, from: told.from });
    case "exited":
    case "lost":
      if (kind === "exited" && asking) return step(change, "ready", unreachable);
      if (kind === "exited" && stage === "discarding") return step(change, change.kept, unreachable);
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
      return told.error === "invalid" ? null : step(change, change.kept, refusal);
    case "rejected":
      return null;
    case "applied":
      return step(change, "applied");
    case "failed":
      return step(change, "failed", { key: change.closure === "" ? "settings.error.prepare_failed" : "settings.error.apply_failed", values: told });
    default:
      throw new Error(`ely-settings-bridge told ${kind}`);
  }
}
