// Pure parts of tools/reference.mjs: arguments, guest commands in the reference VM, QMP input events, frame names and timing, recorded frames.
import { guestRoot, shellQuote } from "./preview.mjs";

/** The reference VM's run script, from the separate flake in reference/. */
export const REFERENCE_VM_ATTR = "./reference#nixosConfigurations.reference.config.system.build.vm";
/** The user reference/vm.nix logs in. */
export const REFERENCE_USER = "ely";

/** The most captures --runs takes: each boots a VM and walks every scene for about ten minutes, so 20 are over three hours. */
export const MAX_RUNS = 20;
const USAGE = `usage: node tools/reference.mjs [--capture [--runs N]], N from 1 to ${MAX_RUNS}`;

/** Parses the command line; --runs N repeats the capture N times; the Windows side passes the copy of this tool inside WSL --vm <built VM>. */
export function parseReferenceArgs(argv) {
  const options = { capture: false, runs: null, vm: null };
  for (let i = 0; i < argv.length; i++) {
    if (argv[i] === "--capture") options.capture = true;
    else if (argv[i] === "--vm" && i + 1 < argv.length) options.vm = argv[++i];
    else if (argv[i] === "--runs" && i + 1 < argv.length) {
      const runs = argv[++i];
      if (!/^[1-9]\d*$/.test(runs) || Number(runs) > MAX_RUNS) throw new Error(`--runs takes a whole number from 1 to ${MAX_RUNS}, not ${runs}\n${USAGE}`);
      options.runs = Number(runs);
    } else throw new Error(`unknown argument ${argv[i]}\n${USAGE}`);
  }
  if (options.runs !== null && !options.capture) throw new Error(`--runs needs --capture\n${USAGE}`);
  return options;
}

/** argv that runs a shell command as REFERENCE_USER in the Hyprland session's environment, with stderr in the output. */
export function referenceUser(command) {
  const user = REFERENCE_USER;
  const runtime = `/run/user/$(id -u ${user})`;
  const env = `export HOME=~${user} XDG_RUNTIME_DIR=${runtime} WAYLAND_DISPLAY=wayland-1 HYPRLAND_INSTANCE_SIGNATURE=$(ls ${runtime}/hypr | head -n 1);`;
  return guestRoot(`setpriv --reuid=${user} --regid=$(id -g ${user}) --init-groups -- bash -c ${shellQuote(`${env} ${command}`)} 2>&1`);
}

/** QMP input-send-event events that move the USB tablet to pixel (x, y) of a width x height screen. */
export function pointerTo(x, y, width, height) {
  const axis = (name, pixel, size) => ({ type: "abs", data: { axis: name, value: Math.round((pixel * 0x7fff) / (size - 1)) } });
  return [axis("x", x, width), axis("y", y, height)];
}

/** Events of one mouse button press or release. */
export function button(name, down) {
  return { type: "btn", data: { down, button: name } };
}

const SHIFTED = { ">": "dot", "<": "comma", "@": "2", "+": "equal", "*": "8", "?": "slash", ":": "semicolon", "_": "minus" };
const PLAIN = { " ": "spc", "\n": "ret", ".": "dot", ",": "comma", "-": "minus", "=": "equal", "/": "slash", ";": "semicolon" };

/** One step per character of text: the QMP key events (qcodes) that type it, shift held where it needs it. */
export function typing(text) {
  return [...text].map((char) => {
    let code;
    let shift = false;
    if (/^[a-z0-9]$/.test(char)) code = char;
    else if (/^[A-Z]$/.test(char)) [code, shift] = [char.toLowerCase(), true];
    else if (char in PLAIN) code = PLAIN[char];
    else if (char in SHIFTED) [code, shift] = [SHIFTED[char], true];
    else throw new Error(`no key for ${JSON.stringify(char)}`);
    return chord(shift ? ["shift", code] : [code]);
  });
}

/** Key events that press qcodes in order and release them in reverse, as a key combination. */
export function chord(codes) {
  const key = (code, down) => ({ type: "key", data: { down, key: { type: "qcode", data: code } } });
  return [...codes.map((code) => key(code, true)), ...codes.toReversed().map((code) => key(code, false))];
}

/** File name of a frame: its index and its time in ms since the step began, so that names sort in time order. */
export function frameName(index, ms) {
  return `${String(index).padStart(4, "0")}_${ms.toFixed(1).padStart(8, "0")}ms.png`;
}

const round = (ms) => Math.round(ms * 10) / 10;

/** The middle value of numbers, or the mean of the middle two of an even count. */
export function median(values) {
  if (!values.length) throw new Error("median of nothing");
  const sorted = values.toSorted((a, b) => a - b);
  const middle = sorted.length >> 1;
  return sorted.length % 2 ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2;
}

/** Intervals between consecutive frame times in ms: count, mean, median and largest, rounded to 0.1 ms; null without two frames. */
export function intervalStats(times) {
  if (times.length < 2) return null;
  const gaps = times.slice(1).map((t, i) => t - times[i]);
  return { count: gaps.length, meanMs: round(gaps.reduce((a, b) => a + b, 0) / gaps.length), medianMs: round(median(gaps)), maxMs: round(Math.max(...gaps)) };
}

const MOMENTS = ["actionStartMs", "actionEndMs", "firstChangeMs", "lastChangeMs"];

/**
 * Per sequence, over runs that each map "<surface>/<name>" to its index.json: the number of runs, and for each moment in MOMENTS and for spanMs (last change
 * minus first change) the least, median and largest value with the values in run order, rounded to 0.1 ms. Only the recorded moments: nothing is read from the frames.
 */
export function summarizeRuns(runs) {
  if (!runs.length) throw new Error("no runs to summarize");
  const names = Object.keys(runs[0]).sort();
  runs.forEach((run, i) => {
    const missing = names.filter((name) => !(name in run));
    const extra = Object.keys(run).filter((name) => !names.includes(name));
    if (missing.length || extra.length) throw new Error(`run ${i + 1} differs from run 1: missing ${missing.join(", ") || "none"}; extra ${extra.join(", ") || "none"}`);
  });
  const range = (values) => ({ min: Math.min(...values), median: round(median(values)), max: Math.max(...values), values });
  return Object.fromEntries(
    names.map((name) => {
      const moments = Object.fromEntries(
        MOMENTS.map((moment) => [
          moment,
          runs.map((run, i) => {
            const value = run[name][moment];
            if (typeof value !== "number") throw new Error(`${name} in run ${i + 1}: ${moment} is ${value}`);
            return value;
          }),
        ]),
      );
      const spans = moments.lastChangeMs.map((last, i) => round(last - moments.firstChangeMs[i]));
      return [name, { runs: runs.length, ...Object.fromEntries(MOMENTS.map((moment) => [moment, range(moments[moment])])), spanMs: range(spans) }];
    }),
  );
}

/** Frames of ffmpeg's framemd5 output for stream 0: ms since the first frame, and whether the picture differs from the one before. */
export function framesFromMd5(text) {
  const tb = /^#tb 0: (\d+)\/(\d+)$/m.exec(text);
  if (!tb) throw new Error(`no #tb 0 line in framemd5 output: ${text.slice(0, 500)}`);
  const msPerTick = (Number(tb[1]) * 1000) / Number(tb[2]);
  const rows = text.split("\n").filter((line) => line.startsWith("0,")).map((line) => line.split(",").map((field) => field.trim()));
  return rows.map(([, , pts, , , hash], i) => ({
    ms: Math.round((Number(pts) - Number(rows[0][2])) * msPerTick * 10) / 10,
    changed: i === 0 || hash !== rows[i - 1][5],
  }));
}

/**
 * ffmpeg select filters that together keep the frames, by index, that changed, in order: one per 100 of them, since ffmpeg 9.0.2 fails to set up a select
 * expression of 101 terms or more ("Cannot allocate memory"). The single quotes keep each filter's commas out of the filter graph's syntax.
 */
export function changedSelects(frames) {
  const kept = frames.flatMap((frame, i) => (frame.changed ? [`eq(n,${i})`] : []));
  if (!kept.length) throw new Error("no changed frame to keep");
  return Array.from({ length: Math.ceil(kept.length / 100) }, (_, chunk) => `select='${kept.slice(chunk * 100, chunk * 100 + 100).join("+")}'`);
}

/** The frames after the first that differ from the one before; throws when there are none, so a sequence whose action showed nothing fails instead of passing as evidence. */
export function changesOf(frames, what) {
  const changed = frames.filter((frame, i) => i > 0 && frame.changed);
  if (!changed.length) throw new Error(`${what}: nothing on screen changed in ${frames.length} frames`);
  return changed;
}

/** IPC target names from `qs ipc show` output (`caelestia shell -s`): one `target <name>` line each. */
export function ipcTargets(text) {
  return text.split("\n").flatMap((line) => /^target (\S+)$/.exec(line.trim())?.slice(1) ?? []);
}

/**
 * How much of the pixel [k, k + 1]² in from both edges of a corner rounded with radius r the shape covers: "full" when its far corner (k, k) is within the arc,
 * "none" when its near corner (k + 1, k + 1) is outside it, else "partial", whose antialiased colour a check cannot rely on.
 */
export function cornerCoverage(r, k) {
  if (k >= r || (r - k) * Math.SQRT2 <= r) return "full";
  if (k + 1 <= r && (r - k - 1) * Math.SQRT2 >= r) return "none";
  return "partial";
}

const bezier = (a, b, u) => 3 * (1 - u) ** 2 * u * a + 3 * (1 - u) * u * u * b + u ** 3;

/** Progress of a design.md motion token at t ms: its cubic bezier over its duration, then the drawerOut rebound ({nudgePx, ms, curve}) past the end and back, in fractions of the travel passed as the second argument. `peakOver` is the curve's largest progress less 1. */
export function tokenMotion({ curve: [x1, y1, x2, y2], ms, rebound }) {
  const at = (curve, x) => {
    if (x <= 0) return 0;
    if (x >= 1) return 1;
    let lo = 0, hi = 1;
    for (let i = 0; i < 60; i++) { const mid = (lo + hi) / 2; if (bezier(curve[0], curve[2], mid) < x) lo = mid; else hi = mid; }
    return bezier(curve[1], curve[3], (lo + hi) / 2);
  };
  const motion = (t, travel) => {
    if (t <= ms || !rebound) return at([x1, y1, x2, y2], t / ms);
    const half = rebound.ms / 2, u = t - ms;
    if (u >= rebound.ms) return 1;
    const out = u <= half ? at(rebound.curve, u / half) : 1 - at(rebound.curve, (u - half) / half);
    return 1 + (out * rebound.nudgePx) / travel;
  };
  let peak = 0;
  for (let i = 0; i <= 4000; i++) peak = Math.max(peak, bezier(y1, y2, i / 4000));
  motion.peakOver = peak - 1;
  return motion;
}

/** Progress of the liquid-motion spring token {stiffness, dampingRatio} at t ms from rest over a travel passed as the second argument, written from the damped oscillator's step response (design.md 1.8) and held at roomPx past the end, where the surface's range stops it; a closing motion rests at the end from its first crossing on. peakOver is the free first overshoot, e^(−πζ/√(1−ζ²)). */
export function springMotion({ stiffness, dampingRatio: z }, { closing = false, roomPx = Infinity } = {}) {
  const w = Math.sqrt(stiffness), root = Math.sqrt(1 - z * z), wd = w * root;
  const crossMs = ((Math.PI - Math.atan(root / z)) / wd) * 1000;
  const free = (t) => (t <= 0 ? 0 : closing && t >= crossMs ? 1 : 1 - Math.exp((-z * w * t) / 1000) * (Math.cos((wd * t) / 1000) + (z / root) * Math.sin((wd * t) / 1000)));
  const motion = (t, travel) => Math.min(free(t), 1 + roomPx / travel);
  motion.peakOver = closing ? 0 : Math.exp((-Math.PI * z) / root);
  return motion;
}

/** Frames of a synthetic recording: one at phase − interval before the motion starts at 0, then one every interval from the phase until untilMs; the edge is the travel times the progress, in whole pixels. */
export function sampleEdge(motion, travel, intervalMs, phaseMs, untilMs = 1500) {
  const frames = [];
  for (let k = -1; phaseMs + k * intervalMs <= untilMs; k++) {
    const ms = phaseMs + k * intervalMs;
    frames.push({ ms, edge: Math.round(motion(ms, travel) * travel) });
  }
  return frames;
}

/** Comparison ranges of design.md 1.8 rule 6 (raw caelestia end points) for the drawers sharing drawerIn and drawerOut. */
export const OPEN = { t50: [0, 123.3], cross: [128.5, 279.8], settle: [89.1, 561.8], overRatio: [0.0093, 0.0306] };
export const CLOSE = { t50: [0, 140.8], cross: [144.6, 326.6], settle: [124.9, 531.7], overPx: [0, 6] };
/** The same for the sidebar's popout, which has its own token (bar/hover-active-window). */
export const POPOUT = { t50: [0, 75.9], cross: [49.2, 155.6], settle: [294.5, 417.2], overRatio: [0.0371, 0.0394] };
/** The lock's large card opening (lock/lock-super-l, its own token cardExpand) and closing back into the square (lock/unlock, drawerOut without the rebound). */
export const CARD = { t50: [48.2, 65.5], cross: [173.7, 263.3], settle: [368.5, 477.9], overRatio: [0.0168, 0.0182] };
export const CARD_CLOSE = { t50: [47.6, 191.3], cross: [169.0, 245.7], settle: [169.0, 245.7], overPx: [0, 1] };

/** Longest frame interval an ElyOS recording may have inside rule 6's window (design.md 1.8). */
export const MAX_FRAME_GAP_MS = 20;

// Times to 0.001 ms, finer than any timestamp, so differences compare at the timestamps' precision and not at float noise.
const q = (ms) => Math.round(ms * 1000) / 1000;

const timingStart = (frames, thresholdPx) => frames.findIndex((f) => Math.abs(f.edge - frames[0].edge) > thresholdPx);

/** Whether rule 6 sets a recording aside, decided before anything is measured on it: a frame interval over maxGapMs from the frame before the timing start until the timing start + the token's settle + maxGapMs, or a recording that ends before then; with no timing start the window is the whole recording. A frame log that `rests` ends where its motion stopped, which is no early end. */
export function frameGapExcluded(frames, { thresholdPx, settleMs, maxGapMs = MAX_FRAME_GAP_MS, rests = false }) {
  const options = { thresholdPx, settleMs, maxGapMs }, end = windowEnd(frames, options);
  return longestGap(frames, options) > maxGapMs || (!rests && end !== Infinity && q(frames.at(-1).ms) < end);
}

const windowEnd = (frames, { thresholdPx, settleMs, maxGapMs }) => {
  const s = timingStart(frames, thresholdPx);
  return s < 1 ? Infinity : q(frames[s].ms + settleMs + maxGapMs);
};

// The longest frame interval inside rule 6's window.
const longestGap = (frames, options) => {
  const end = windowEnd(frames, options);
  let gap = 0;
  for (let i = Math.max(1, timingStart(frames, options.thresholdPx)); i < frames.length && q(frames[i - 1].ms) < end; i++) gap = Math.max(gap, q(frames[i].ms - frames[i - 1].ms));
  return gap;
};

/** design.md 1.8 measures of one recording ({ms, edge} frames; frame 0 holds the start position, the last the end). Each moment is the interval [event frame's previous frame − start frame, event frame − start frame's previous frame]; start and startBefore are the timing start frame's time and its previous frame's. */
export function motionMeasures(frames, { thresholdPx }) {
  const base = frames[0].edge, final = frames.at(-1).edge, dir = Math.sign(final - base), travel = Math.abs(final - base);
  if (travel === 0) throw new Error("the edge ends where it started");
  const s = timingStart(frames, thresholdPx);
  if (s < 1) throw new Error(s < 0 ? "the edge never leaves its start" : "the first frame has already moved");
  const from = (pred) => { const i = frames.findIndex((f, j) => j >= s && pred(f)); if (i < 0) throw new Error("the edge never reaches its end"); return i; };
  const h = from((f) => (f.edge - base) * dir * 2 >= travel), c = from((f) => (f.edge - final) * dir >= 0);
  let k = frames.length - 1;
  while (k > s && Math.abs(frames[k - 1].edge - final) <= 1) k--;
  const span = (i) => [q(frames[i - 1].ms - frames[s].ms), q(frames[i].ms - frames[s - 1].ms)];
  const extreme = frames.reduce((e, f) => ((f.edge - e) * dir > 0 ? f.edge : e), base);
  const between = new Set(frames.slice(s, c + 1).filter((f) => (f.edge - base) * dir > 0 && (final - f.edge) * dir > 0).map((f) => f.edge)).size;
  return { travel, t50: span(h), cross: span(c), settle: span(k), overPx: Math.max(0, (extreme - final) * dir), between, start: frames[s].ms, startBefore: frames[s - 1].ms };
}

/** A token's own moments for a travel, measured exactly like a recording (whole pixels, the same events) on frames 0.01 ms apart; each is the middle of its 0.02 ms interval. alternatives are the earlier settles a recording sees when it misses trailing excursions beyond ±1 px shorter than maxGapMs, each with those excursions as [a, b] ms after the timing start, nearest first. */
export function predictMotion(motion, travel, { thresholdPx = 5, untilMs = 1500, maxGapMs = MAX_FRAME_GAP_MS } = {}) {
  const frames = sampleEdge(motion, travel, 0.01, 0, untilMs), m = motionMeasures(frames, { thresholdPx });
  const mid = ([lo, hi]) => q((lo + hi) / 2), s = timingStart(frames, thresholdPx), final = frames.at(-1).edge, t0 = frames[s].ms;
  const runs = [];
  for (let i = s; i < frames.length; i++) {
    if (Math.abs(frames[i].edge - final) <= 1) continue;
    if (runs.length && runs.at(-1).last === i - 1) runs.at(-1).last = i;
    else runs.push({ first: i, last: i });
  }
  const alternatives = [], missed = [];
  while (runs.length > 1 && q(frames[runs.at(-1).last + 1].ms - frames[runs.at(-1).first].ms) < maxGapMs) {
    const run = runs.pop();
    missed.push([q(frames[run.first].ms - t0 + 0.01), q(frames[run.last].ms - t0)]);
    const k = runs.at(-1).last + 1;
    alternatives.push({ settle: q((frames[k - 1].ms + frames[k].ms) / 2 - (t0 + frames[s - 1].ms) / 2), excursions: [...missed] });
  }
  return { t50: mid(m.t50), cross: mid(m.cross), settle: mid(m.settle), alternatives };
}

/** The token settles a recording may show: the predicted one, and each earlier one for which some true start in (startBefore, start] has every frame miss all its excursions (a frame at f catches an excursion [a, b] after the start for starts in [f − b, f − a]). */
export function allowedSettles(frames, measures, predicted) {
  const lo = q(measures.startBefore), hi = q(measures.start);
  const avoidable = (excursions) => {
    const caught = excursions.flatMap(([a, b]) => frames.map((f) => [q(f.ms - b), q(f.ms - a)])).filter(([l, r]) => r > lo && l <= hi).sort((x, y) => x[0] - y[0]);
    let covered = lo;
    for (const [l, r] of caught) {
      if (l > covered) return true;
      covered = Math.max(covered, r);
      if (covered >= hi) return false;
    }
    return covered < hi;
  };
  return [predicted.settle, ...predicted.alternatives.filter((alt) => avoidable(alt.excursions)).map((alt) => alt.settle)];
}

/** design.md 1.8 rule 6 over recordings of one action (frame logs that end where their motion stopped when `rests`). Recordings frameGapExcluded sets aside are never measured; fewer than minRecordings left throws. For t50 and the first crossing the medians of the interval ends must contain the token's predicted value; every recording's settle interval must contain one of its allowedSettles. Each moment's medians must meet caelestia's range when the token's prediction lies inside it; the medians of each recording's overshoot ratio ±0.5 px on its own travel must meet the ratio range (the px range for the close group; at most 1 px each when peakOver × travel is under 1 px); every recording must pass the edge through at least 2 positions on the way. */
export function judgeMotion(recordings, { t50, cross, settle, overPx, overRatio, peakOver, predicted, thresholdPx = 5, maxGapMs = MAX_FRAME_GAP_MS, minRecordings = 5, rests = false }) {
  const usable = recordings.filter((frames) => !frameGapExcluded(frames, { thresholdPx, settleMs: predicted.settle, maxGapMs, rests }));
  if (usable.length < minRecordings) throw new Error(`only ${usable.length} of ${recordings.length} recordings are usable, rule 6 needs ${minRecordings}`);
  const kept = usable.map((frames) => motionMeasures(frames, { thresholdPx }));
  const failures = [];
  const meets = (low, high, [lo, hi]) => high >= lo && low <= hi;
  const holds = (v, [low, high]) => q(v) >= q(low) && q(v) <= q(high);
  for (const [name, range] of Object.entries({ t50, cross, settle })) {
    const low = median(kept.map((m) => m[name][0])), high = median(kept.map((m) => m[name][1]));
    if (holds(predicted[name], range) && !meets(q(low), q(high), range)) failures.push(name);
    const tokenHolds = name === "settle" ? kept.every((m, i) => allowedSettles(usable[i], m, predicted).some((v) => holds(v, m.settle))) : holds(predicted[name], [low, high]);
    if (!tokenHolds) failures.push(`token ${name}`);
  }
  if (overPx) { if (!meets(median(kept.map((m) => m.overPx)), median(kept.map((m) => m.overPx)), overPx)) failures.push("over"); }
  else if (peakOver * median(kept.map((m) => m.travel)) < 1) { if (kept.some((m) => m.overPx > 1)) failures.push("over"); }
  else if (!meets(median(kept.map((m) => (m.overPx - 0.5) / m.travel)), median(kept.map((m) => (m.overPx + 0.5) / m.travel)), overRatio)) failures.push("over");
  if (kept.some((m) => m.between < 2)) failures.push("between");
  return { failures, excluded: recordings.length - kept.length };
}

/** design.md 1.8 rule 6 for the liquid motion over a surface's frame logs of one action ({ms, edge} frames, the last where the motion rests), all of one travel: recordings frameGapExcluded sets aside are never measured, fewer than minRecordings left throws. Against springMotion's prediction for that travel and roomPx (the range less the end, Infinity when the edge moves away from its range): the medians of the t50 and crossing interval ends contain the prediction, every recording's settle interval one of its allowedSettles (②); every recording's overshoot is within ③'s interval for its longest frame interval g in the window, [min(R, P₀ − ω²·P₀·g²/8) − 0.5, min(P₀, R) + 0.5] px, at most 1 px when closing or when P₀ is under 1 px; every recording passes the edge through at least 2 positions on the way (④). */
export function judgeSpring(recordings, { spring, closing = false, roomPx = Infinity, thresholdPx = 5, maxGapMs = MAX_FRAME_GAP_MS, minRecordings = 5 }) {
  const travels = [...new Set(recordings.map((frames) => Math.abs(frames.at(-1).edge - frames[0].edge)))];
  if (travels.length !== 1) throw new Error(`the recordings travel ${travels.join(", ")} px; rule 6 judges one travel`);
  const motion = springMotion(spring, { closing, roomPx });
  const predicted = predictMotion(motion, travels[0], { thresholdPx, maxGapMs });
  const options = { thresholdPx, settleMs: predicted.settle, maxGapMs };
  const usable = recordings.filter((frames) => !frameGapExcluded(frames, { ...options, rests: true }));
  if (usable.length < minRecordings) throw new Error(`only ${usable.length} of ${recordings.length} recordings are usable, rule 6 needs ${minRecordings}`);
  const kept = usable.map((frames) => motionMeasures(frames, { thresholdPx }));
  const failures = [];
  for (const name of ["t50", "cross"]) {
    const low = median(kept.map((m) => m[name][0])), high = median(kept.map((m) => m[name][1]));
    if (q(predicted[name]) < q(low) || q(predicted[name]) > q(high)) failures.push(`token ${name}`);
  }
  if (!kept.every((m, i) => allowedSettles(usable[i], m, predicted).some((v) => q(v) >= q(m.settle[0]) && q(v) <= q(m.settle[1])))) failures.push("token settle");
  const w2 = spring.stiffness, free = motion.peakOver * travels[0];
  const overs = usable.map((frames) => {
    if (closing || free < 1) return [0, 1];
    const g = longestGap(frames, options) / 1000;
    return [Math.min(roomPx, free - (w2 * free * g * g) / 8) - 0.5, Math.min(free, roomPx) + 0.5];
  });
  if (kept.some((m, i) => m.overPx < overs[i][0] || m.overPx > overs[i][1])) failures.push("over");
  if (kept.some((m) => m.between < 2)) failures.push("between");
  return { failures, excluded: recordings.length - kept.length, predicted, measured: kept.map((m, i) => ({ t50: m.t50, cross: m.cross, settle: m.settle, overPx: m.overPx, over: overs[i], between: m.between })) };
}
