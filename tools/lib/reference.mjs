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
