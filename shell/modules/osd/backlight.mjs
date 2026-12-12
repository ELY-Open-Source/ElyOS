// When the OSD reads the backlight, apart from QML so tools/lib/osd-backlight.test.mjs can drive it: one read at a time, a request during a read starts one more read once it ends, so the last change is read, and each read carries whether a request it answers asked to open the OSD.

export function initial() {
  return { running: null, queued: null };
}

export function request(state, show) {
  if (state.running === null) return { state: { running: { show }, queued: null }, start: true };
  return { state: { running: state.running, queued: { show: show || state.queued?.show === true } }, start: false };
}

// show is the ended read's own.
export function finished(state) {
  const show = state.running.show;
  if (state.queued !== null) return { state: { running: state.queued, queued: null }, start: true, show };
  return { state: initial(), start: false, show };
}
