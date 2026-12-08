// The Linux side of tools/reference.mjs: starts the reference VM, waits for the caelestia shell, and with --capture walks its surfaces: input through QMP, pictures recorded in the guest and handed out through the VM's shared xchg directory.
import { mkdirSync, renameSync, rmdirSync, rmSync, writeFileSync } from "node:fs";
import path from "node:path";
import { performance } from "node:perf_hooks";
import { setTimeout as delay } from "node:timers/promises";
import { pollUntil } from "./poll.mjs";
import { connectAgent, STEPS, startVm, withVm } from "./preview-run.mjs";
import { vmLayout } from "./preview.mjs";
import { Qmp } from "./qmp.mjs";
import { button, changedSelects, changesOf, chord, exportedFrameNumber, frameName, framesFromMd5, intervalStats, ipcTargets, observedFrame, pointerTo, referenceUser, typing, windowsOverRegion } from "./reference.mjs";

const SIGNALS = ["SIGINT", "SIGTERM", "SIGHUP"];
/** How long the shell may take to answer IPC after boot: the first start compiles its QML on a software-rendered display. */
const SHELL_TIMEOUT_MS = 300000;
/** The recording in guest RAM. */
const RECORDING = "/dev/shm/reference.nut";
// The IPC targets the scenes call; the shell is ready once `caelestia shell -s` succeeds and lists all of them.
const TARGETS = ["drawers", "idleInhibitor", "lock", "notifs", "toaster"];

function log(message) {
  console.log(`[reference] ${message}`);
}

/**
 * Drives the running reference VM: guest commands through the agent, input through QMP, stills with grim and sequences
 * with wf-recorder in the guest; xchg is the host side of the guest's /tmp/xchg, outDir where the files end up.
 */
export class Stage {
  #agent;
  #qmp;
  #xchg;
  #outDir;
  #signal;
  #size;
  /** Each file and directory handed out through xchg gets a new name: the guest caches the entries the host moves away. */
  #handed = 0;

  constructor(agent, qmp, xchg, outDir, signal, size) {
    this.#agent = agent;
    this.#qmp = qmp;
    this.#xchg = xchg;
    this.#outDir = outDir;
    this.#signal = signal;
    this.#size = size;
  }

  /** The screen's { width, height } in pixels. */
  get size() {
    return this.#size;
  }

  /** Runs a shell command as the session user; returns { code, signal, stdout } whatever the exit. */
  run(command, { timeoutMs = 60000 } = {}) {
    return this.#agent.exec(referenceUser(command), { timeoutMs, signal: this.#signal });
  }

  /** Runs a shell command as the session user; returns its output, and throws on a non-zero exit unless allowFail. */
  async user(command, { allowFail = false, timeoutMs = 60000 } = {}) {
    const result = await this.run(command, { timeoutMs });
    if (result.code !== 0 && !allowFail) throw new Error(`${command} exited with ${result.code ?? result.signal} in the guest: ${result.stdout.slice(-2000)}`);
    return result.stdout;
  }

  #dir(surface) {
    const dir = path.join(this.#outDir, surface);
    mkdirSync(dir, { recursive: true });
    return dir;
  }

  /** The guest clock in ms. */
  async #guestMs() {
    return Number(BigInt((await this.user("date +%s%N")).trim()) / 1000n) / 1000;
  }

  /** Saves the screen with the pointer as <surface>/<name>.png. */
  async shot(surface, name) {
    const shot = `shot-${++this.#handed}.png`;
    await this.user(`grim -c /tmp/xchg/${shot}`);
    renameSync(path.join(this.#xchg, shot), path.join(this.#dir(surface), `${name}.png`));
    log(`${surface}/${name}.png`);
  }

  /**
   * Records the screen continuously (wf-recorder -D: without it the recorder waits for damage and cannot stop on a still screen) from now until afterMs past the end of action, which runs at leadMs; writes the frames to
   * <surface>/<name>/ as frameName gives them (only frames that differ from the one before), and index.json with every frame's time since the first frame, whether it
   * changed, when the action ran on the guest clock, and the intervals. Each entry of observe, { <name>: { region: { x, y, w, h }, windows: [class], ...rule } }, also saves the frame
   * observedFrame picks from the frames of that region of the screen as <name>.png in that directory, a name that stays the same across captures; before the
   * recording and after it, every window over the region must be of one of those classes.
   */
  async sequence(surface, name, action, { leadMs = 300, afterMs = 1500, observe = {} } = {}) {
    const dir = path.join(this.#dir(surface), name);
    rmSync(dir, { recursive: true, force: true });
    mkdirSync(dir, { recursive: true });
    await this.#onlyWindows(surface, name, observe);
    const launched = Number(BigInt((await this.user(`rm -f ${RECORDING}; date +%s%N; setsid -f wf-recorder -D -y -c rawvideo -f ${RECORDING} >${RECORDING}.log 2>&1 </dev/null`)).trim()) / 1000n) / 1000;
    await this.wait(leadMs);
    const actionAt = (await this.#guestMs()) - launched;
    await action();
    const actionDone = (await this.#guestMs()) - launched;
    await this.wait(afterMs);
    const md5 = await this.user(
      `pkill -INT -x wf-recorder; while pgrep -x wf-recorder >/dev/null; do sleep 0.05; done; cat ${RECORDING}.log >&2; ffmpeg -v error -i ${RECORDING} -f framemd5 - 2>/dev/null`,
      { timeoutMs: 120000 },
    );
    const frames = framesFromMd5(md5);
    changesOf(frames, `${surface}/${name}`);
    await this.#onlyWindows(surface, name, observe);
    const frameDir = `frames-${++this.#handed}`;
    const number = (n) => String(n).padStart(4, "0");
    // Observed frames are copied in the guest, beside the export, and only renamed here like every other frame.
    const observed = [];
    for (const [shot, { region, windows: _allowed, ...rule }] of Object.entries(observe)) {
      const regionFrames = framesFromMd5(await this.user(`ffmpeg -v error -i ${RECORDING} -vf crop=${region.w}:${region.h}:${region.x}:${region.y} -f framemd5 - 2>/dev/null`, { timeoutMs: 120000 }));
      if (regionFrames.length !== frames.length) throw new Error(`${surface}/${name}: ${regionFrames.length} frames in region ${shot}, ${frames.length} on the screen`);
      const i = regionFrames.indexOf(observedFrame(regionFrames, rule, { actionEndMs: actionDone }));
      observed.push({ shot, region, rule, i, copy: `&& cp /tmp/xchg/${frameDir}/${number(exportedFrameNumber(frames, i))}.png /tmp/xchg/${frameDir}/${shot}.png ` });
    }
    await this.user(
      `mkdir /tmp/xchg/${frameDir} ${changedSelects(frames)
        .map((select, chunk) => `&& ffmpeg -v error -i ${RECORDING} -vf "${select}" -fps_mode passthrough -start_number ${chunk * 100} /tmp/xchg/${frameDir}/%04d.png `)
        .join("")}${observed.map((o) => o.copy).join("")}&& rm -f ${RECORDING}`,
      { timeoutMs: 300000 },
    );
    const round = (ms) => Math.round(ms * 10) / 10;
    let kept = 0;
    let file;
    // Unchanged frames are not written again: their entry names the last changed frame's file.
    const index = frames.map((frame, i) => {
      if (frame.changed) {
        file = frameName(i, frame.ms);
        renameSync(path.join(this.#xchg, frameDir, `${number(kept++)}.png`), path.join(dir, file));
      }
      return { file, ms: frame.ms, changed: frame.changed };
    });
    const observations = Object.fromEntries(
      observed.map(({ shot, region, rule, i }) => {
        renameSync(path.join(this.#xchg, frameDir, `${shot}.png`), path.join(dir, `${shot}.png`));
        return [shot, { region, rule, file: index[i].file, ms: index[i].ms }];
      }),
    );
    rmdirSync(path.join(this.#xchg, frameDir));
    const changed = index.filter((frame) => frame.changed && frame !== index[0]);
    const intervals = intervalStats(index.map((frame) => frame.ms));
    writeFileSync(
      path.join(dir, "index.json"),
      `${JSON.stringify({ clock: "frame ms count from the recorder's first frame; action ms from the recorder's launch, a few tens of ms earlier", actionStartMs: round(actionAt), actionEndMs: round(actionDone), firstChangeMs: changed[0]?.ms ?? null, lastChangeMs: changed.at(-1)?.ms ?? null, intervals, observations, frames: index }, null, 2)}\n`,
    );
    log(`${surface}/${name}/: ${index.length} frames (${changed.length} changed, ${changed[0]?.ms ?? "-"}–${changed.at(-1)?.ms ?? "-"} ms), action ${round(actionAt)}–${round(actionDone)} ms, interval mean ${intervals?.meanMs} ms, median ${intervals?.medianMs} ms, max ${intervals?.maxMs} ms`);
  }

  /** Throws unless every window that can be drawn over an observation's region is of a class the observation allows. */
  async #onlyWindows(surface, name, observe) {
    for (const [shot, { region, windows }] of Object.entries(observe)) {
      if (!region || !windows) throw new Error(`${surface}/${name}: observation ${shot} needs a region and the window classes allowed over it`);
      const over = windowsOverRegion(JSON.parse(await this.user("hyprctl clients -j")), JSON.parse(await this.user("hyprctl monitors -j")), region);
      const foreign = over.filter((client) => !windows.includes(client.class));
      if (foreign.length) throw new Error(`${surface}/${name}: observation ${shot} has windows over its region: ${foreign.map((client) => `${client.class} "${client.title}" at ${client.at} size ${client.size}`).join("; ")}`);
    }
  }

  async #input(events) {
    await this.#qmp.execute("input-send-event", { events });
  }

  /** Moves the pointer to pixel (x, y); with steps, through that many points on the line from (fromX, fromY). */
  async pointer(x, y, { from = null, steps = 1, stepMs = 16 } = {}) {
    const { width, height } = this.size;
    for (let i = 1; i <= steps; i++) {
      const [px, py] = from ? [from[0] + ((x - from[0]) * i) / steps, from[1] + ((y - from[1]) * i) / steps] : [x, y];
      await this.#input(pointerTo(Math.round(px), Math.round(py), width, height));
      if (i < steps) await delay(stepMs);
    }
  }

  async click(name = "left") {
    await this.#input([button(name, true)]);
    await this.#input([button(name, false)]);
  }

  /** Types text key by key. */
  async type(text, keyMs = 40) {
    for (const events of typing(text)) {
      await this.#input(events);
      await delay(keyMs);
    }
  }

  /** Presses one key combination of qcodes, such as ["meta_l", "a"]. */
  async keys(codes) {
    await this.#input(chord(codes));
  }

  wait(ms) {
    return delay(ms, undefined, { signal: this.#signal });
  }
}

/**
 * Runs the reference VM: with a window until it is closed or the user presses Ctrl+C, or with capture headless through
 * scenes(stage) and then shut down. Captures go to <worktree>/.cache/reference/. Returns the exit code.
 */
export function reference(vm, worktree, { capture, scenes }) {
  const layout = vmLayout(worktree, "reference");
  return withVm(layout, "reference", async (run) => {
    STEPS.mkdirSync(layout.dir, { recursive: true });
    log(`VM files: ${layout.dir}; sockets: ${layout.tmp} (guest agent qga.sock, QMP qmp.sock); TCP ports: none`);
    const vmGone = new AbortController();
    let stopped = false;
    const stop = () => {
      stopped = true;
      run.stop();
    };
    for (const signal of SIGNALS) process.on(signal, stop);
    let agent;
    let qmp;
    try {
      const exited = run.exited();
      exited.then(
        (code) => vmGone.abort(new Error(`the VM exited with ${code}`)),
        (error) => vmGone.abort(error),
      );
      await startVm(run, vm, layout, worktree, capture, STEPS);
      agent = await connectAgent(layout, vmGone.signal);
      log("guest agent connected; waiting for the caelestia shell to answer IPC");
      const started = performance.now();
      const probe = new Stage(agent, null, null, null, vmGone.signal, null);
      let last = "";
      try {
        await pollUntil(
          async () => {
            const result = await probe.run("caelestia shell -s", { timeoutMs: 30000 });
            last = result.stdout;
            const listed = ipcTargets(last);
            return result.code === 0 && TARGETS.every((target) => listed.includes(target));
          },
          { timeoutMs: SHELL_TIMEOUT_MS, intervalMs: 2000, what: "the caelestia shell to list its IPC targets (caelestia shell -s)", signal: vmGone.signal },
        );
      } catch (error) {
        const state = await probe.user("hyprctl instances; pgrep -af 'Hyprland|quickshell|caelestia'; journalctl -b -n 60 --no-pager -u greetd; journalctl -b -n 80 --no-pager _UID=$(id -u)", { allowFail: true }).catch((e) => e.message);
        throw new Error(`${error.message}\nlast output of caelestia shell -s: ${last.slice(-2000)}\nguest state:\n${state.slice(-8000)}`);
      }
      log(`shell answers IPC after ${Math.round((performance.now() - started) / 1000)} s`);
      // A wallpaper, set as the shell's README (PFP/Wallpapers) does.
      await probe.user("caelestia wallpaper -f ~/Pictures/Wallpapers/nineish-dark-gray.png");
      if (!capture) {
        log("desktop ready; close the QEMU window or press Ctrl+C to stop the VM");
        const code = await exited;
        log(`VM exited: ${code}`);
        return code === 0 || stopped ? 0 : 1;
      }
      const [monitor] = JSON.parse(await probe.user("hyprctl monitors -j"));
      qmp = await Qmp.connect(path.posix.relative(process.cwd(), path.posix.join(layout.tmp, "qmp.sock")));
      const outDir = path.join(worktree, ".cache", "reference");
      mkdirSync(outDir, { recursive: true });
      await scenes(new Stage(agent, qmp, path.posix.join(layout.tmp, "xchg"), outDir, vmGone.signal, { width: monitor.width, height: monitor.height }));
      log("capture done; shutting the VM down");
      agent.send("guest-shutdown");
      const code = await exited;
      log(`VM exited: ${code}`);
      return code === 0 ? 0 : 1;
    } finally {
      qmp?.close();
      agent?.close();
      for (const signal of SIGNALS) process.off(signal, stop);
    }
  });
}
