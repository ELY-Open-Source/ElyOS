// When the OSD reads the backlight, apart from QML so tools/lib/osd-backlight.test.mjs can drive it: one read at a time, and a request during a read starts one more read once it ends, so the last change is read.

export function initial() {
  return { running: false, pending: false };
}

export function request(state) {
  if (state.running) return { state: { running: true, pending: true }, start: false };
  return { state: { running: true, pending: false }, start: true };
}

export function finished(state) {
  if (state.pending) return { state: { running: true, pending: false }, start: true };
  return { state: initial(), start: false };
}
