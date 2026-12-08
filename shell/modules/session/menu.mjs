// The session menu's state, apart from QML so tools/lib/session-menu.test.mjs can drive it: whether it is open, the action in flight (-1 for none) and the last failure.
// The action in flight belongs to its command, not to the menu: closing and reopening keeps it, and its result goes to it alone.

export function initial() {
  return { open: false, busy: -1, error: null };
}

export function open(state) {
  return Object.assign({}, state, { open: true });
}

export function close(state) {
  return Object.assign({}, state, { open: false });
}

// Starts action from the open menu when nothing is in flight; start says whether its command must run.
export function run(state, action) {
  if (!state.open || state.busy !== -1) return { state, start: false };
  return { state: Object.assign({}, state, { busy: action, error: null }), start: true };
}

function fail(state, action, detail) {
  return { state: Object.assign({}, state, { busy: -1, error: { action, detail } }), effect: "fail" };
}

// The command of action has ended: outcome {began, code, errors}. A confirmed action then runs its one confirmation, the others wait for the session to end.
export function exited(state, action, outcome, confirm) {
  if (!outcome.began || outcome.code !== 0 || outcome.errors !== "") return fail(state, action, outcome.errors);
  return { state, effect: confirm ? "confirm" : "wait" };
}

// Whether a confirmation's outcome is its deadline: timeout --signal=KILL ends itself with SIGKILL too, which Quickshell reports as a crash with code 9.
export function atDeadline(outcome) {
  return outcome.began && outcome.crashed && outcome.code === 9;
}

// The one confirmation of action has ended: outcome {began, code, crashed, errors}. A normal exit 0 succeeded; any other end failed, with its stderr as the detail except at the deadline.
export function confirmed(state, action, outcome) {
  if (outcome.began && !outcome.crashed && outcome.code === 0) return { state: Object.assign({}, state, { busy: -1, error: null }), effect: "close" };
  return fail(state, action, outcome.began && !atDeadline(outcome) ? outcome.errors : "");
}

// The error's display time is over; a newer error stays.
export function expire(state, error) {
  return state.error === error ? Object.assign({}, state, { error: null }) : state;
}

// What a key press does: keys and modifiers are Qt's codes, letters the actions' shortcuts in order. Letters and activation take no modifier but keypad.
export function keyCommand(key, modifiers, keys, flags, letters) {
  const extra = modifiers & ~flags.keypad;
  if (key === keys.escape) return { type: "close" };
  if ((extra & ~flags.shift) === 0) {
    if (key === keys.left || key === keys.backtab) return { type: "move", by: -1 };
    if (key === keys.right || key === keys.tab) return { type: "move", by: 1 };
  }
  if (extra !== 0) return null;
  if (key === keys.enter || key === keys.returnKey || key === keys.space) return { type: "activate" };
  const action = letters.indexOf(key);
  return action === -1 ? null : { type: "run", action };
}
