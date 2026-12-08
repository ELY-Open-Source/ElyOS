// Pure parts of tools/reference.mjs: arguments, guest commands in the reference VM, QMP input events, frame names and timing, recorded frames.
import { guestRoot, shellQuote } from "./preview.mjs";

/** The reference VM's run script, from the separate flake in reference/. */
export const REFERENCE_VM_ATTR = "./reference#nixosConfigurations.reference.config.system.build.vm";
/** The user reference/vm.nix logs in. */
export const REFERENCE_USER = "ely";

const USAGE = "usage: node tools/reference.mjs [--capture]";

/** Parses the command line; the Windows side passes the copy of this tool inside WSL --vm <built VM>. */
export function parseReferenceArgs(argv) {
  const options = { capture: false, vm: null };
  for (let i = 0; i < argv.length; i++) {
    if (argv[i] === "--capture") options.capture = true;
    else if (argv[i] === "--vm" && i + 1 < argv.length) options.vm = argv[++i];
    else throw new Error(`unknown argument ${argv[i]}\n${USAGE}`);
  }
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

/** Intervals between consecutive frame times in ms: count, mean, median and largest, rounded to 0.1 ms; null without two frames. */
export function intervalStats(times) {
  if (times.length < 2) return null;
  const gaps = times.slice(1).map((t, i) => t - times[i]);
  const sorted = gaps.toSorted((a, b) => a - b);
  const round = (ms) => Math.round(ms * 10) / 10;
  const middle = sorted.length >> 1;
  const median = sorted.length % 2 ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2;
  return { count: gaps.length, meanMs: round(gaps.reduce((a, b) => a + b, 0) / gaps.length), medianMs: round(median), maxMs: round(sorted.at(-1)) };
}

/** Frames of ffmpeg's framemd5 output for stream 0: ms since the first frame, whether the picture differs from the one before, and its hash. */
export function framesFromMd5(text) {
  const tb = /^#tb 0: (\d+)\/(\d+)$/m.exec(text);
  if (!tb) throw new Error(`no #tb 0 line in framemd5 output: ${text.slice(0, 500)}`);
  const msPerTick = (Number(tb[1]) * 1000) / Number(tb[2]);
  const rows = text.split("\n").filter((line) => line.startsWith("0,")).map((line) => line.split(",").map((field) => field.trim()));
  return rows.map(([, , pts, , , hash], i) => ({
    ms: Math.round((Number(pts) - Number(rows[0][2])) * msPerTick * 10) / 10,
    changed: i === 0 || hash !== rows[i - 1][5],
    hash,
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
 * The frame an observation names, from the frames of the region it watches: { restMs, withinMs } is the first frame that starts at least restMs of the region
 * unchanged and different from frame 0, before the action, and it must begin no later than withinMs after actionEndMs, so a picture that comes to rest only after a
 * drawer hid again fails rather than passes; { afterFirstChangeMs } is the last frame shown at or before that many ms after the first change, which must fall before
 * the last change. Times rather than frame numbers, so a re-capture names the same state.
 */
export function observedFrame(frames, rule, { actionEndMs } = {}) {
  const changes = frames.filter((frame, i) => i > 0 && frame.changed);
  if (!changes.length) throw new Error("no change after the first frame to observe");
  if (typeof rule.restMs === "number") {
    if (typeof rule.withinMs !== "number" || typeof actionEndMs !== "number") throw new Error("a rest needs withinMs and the action's end");
    const end = frames.at(-1).ms;
    const rest = changes.find((frame) => {
      if (frame.hash === frames[0].hash) return false;
      const next = changes.find((later) => later.ms > frame.ms);
      return (next?.ms ?? end) - frame.ms >= rule.restMs;
    });
    if (!rest) throw new Error(`no stretch of ${rule.restMs} ms in the region that differs from before the action`);
    const latest = actionEndMs + rule.withinMs;
    if (rest.ms > latest) throw new Error(`the region came to rest at ${rest.ms} ms, past ${latest} ms (${rule.withinMs} ms after the action ended)`);
    return rest;
  }
  if (typeof rule.afterFirstChangeMs === "number") {
    const at = changes[0].ms + rule.afterFirstChangeMs;
    if (at >= changes.at(-1).ms) throw new Error(`${rule.afterFirstChangeMs} ms after the first change is past the last change at ${changes.at(-1).ms} ms`);
    return frames.findLast((frame) => frame.ms <= at);
  }
  throw new Error(`unknown observation rule ${JSON.stringify(rule)}`);
}

/** The number, counting from 0, of the file changedSelects' export writes for the picture frames[i] shows: the changed frames up to it, less one. */
export function exportedFrameNumber(frames, i) {
  return frames.slice(0, i + 1).filter((frame) => frame.changed).length - 1;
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

/** The windows of `hyprctl clients -j` that can be drawn over region: mapped, not hidden, on a monitor's active or special workspace or pinned, and meeting it. */
export function windowsOverRegion(clients, monitors, region) {
  const shown = new Set(monitors.flatMap((monitor) => [monitor.activeWorkspace.address, monitor.specialWorkspace.address]).filter((address) => address !== ""));
  return clients.filter(
    (client) =>
      client.mapped &&
      !client.hidden &&
      (client.pinned || shown.has(client.workspace.address)) &&
      client.at[0] < region.x + region.w &&
      region.x < client.at[0] + client.size[0] &&
      client.at[1] < region.y + region.h &&
      region.y < client.at[1] + client.size[1],
  );
}
