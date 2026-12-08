// What tools/reference.mjs --capture walks through in the caelestia shell: each surface's still layout and the frame sequences of opening, closing, hovering and switching. Coordinates are for the VM's 1280x800 screen.
const CENTER = [640, 400];
const DRAWERS = ["dashboard", "launcher", "session", "sidebar", "utilities", "osd"];
const SUPER = "meta_l";
const WALLPAPERS = "~/Pictures/Wallpapers";

/** Closes every open drawer, leaves the pointer at the centre and waits for the screen to settle. */
async function reset(stage) {
  await stage.pointer(...CENTER);
  for (const drawer of DRAWERS) {
    if ((await stage.user(`caelestia shell drawers isOpen ${drawer}`)).trim() === "1") await stage.user(`caelestia shell drawers toggle ${drawer}`);
  }
  await stage.wait(1200);
}

const toggle = (stage, drawer) => () => stage.user(`caelestia shell drawers toggle ${drawer}`);

async function windows(stage) {
  await stage.shot("background", "desktop-empty");
  await stage.sequence("windows", "open-first", () => stage.keys([SUPER, "t"]), { afterMs: 2000 });
  await stage.shot("windows", "one-window");
  await stage.sequence("windows", "open-second", () => stage.keys([SUPER, "t"]), { afterMs: 2000 });
  await stage.shot("windows", "two-windows");
  await stage.sequence("windows", "fullscreen-on", () => stage.keys([SUPER, "f"]));
  await stage.sequence("windows", "fullscreen-off", () => stage.keys([SUPER, "f"]));
  await stage.sequence("windows", "float-toggle", () => stage.keys([SUPER, "alt", "spc"]));
  await stage.sequence("windows", "tile-toggle", () => stage.keys([SUPER, "alt", "spc"]));
  await stage.sequence("windows", "workspace-2", () => stage.keys([SUPER, "2"]));
  await stage.shot("windows", "workspace-2-empty");
  await stage.sequence("windows", "workspace-1", () => stage.keys([SUPER, "1"]));
  await stage.sequence("windows", "special-open", () => stage.keys([SUPER, "s"]));
  await stage.shot("windows", "special");
  await stage.sequence("windows", "special-close", () => stage.keys([SUPER, "s"]));
  // The left tile, where the closed window was, with only the scene's own foot windows over it, so nothing else there can be taken for the first change.
  await stage.sequence("windows", "close-one", () => stage.keys([SUPER, "q"]), { observe: { closing: { region: { x: 70, y: 20, w: 560, h: 760 }, windows: ["foot"], afterFirstChangeMs: 180 } } });
}

async function bar(stage) {
  await stage.shot("bar", "static-one-window");
  await stage.sequence("bar", "hover-active-window", () => stage.pointer(30, 380, { from: CENTER, steps: 12 }));
  await stage.shot("bar", "popout-active-window");
  await stage.sequence("bar", "hover-switch-to-status-icons", () => stage.pointer(30, 690, { from: [30, 380], steps: 12 }));
  await stage.shot("bar", "popout-status-icons");
  await stage.sequence("bar", "hover-switch-to-tray", () => stage.pointer(30, 500, { from: [30, 690], steps: 8 }));
  await stage.shot("bar", "popout-tray");
  await stage.sequence("bar", "hover-switch-to-clock", () => stage.pointer(30, 595, { from: [30, 500], steps: 8 }));
  await stage.shot("bar", "hover-clock");
  await stage.sequence("bar", "hover-switch-to-power", () => stage.pointer(30, 770, { from: [30, 595], steps: 8 }));
  await stage.sequence("bar", "hover-leave", () => stage.pointer(...CENTER, { from: [30, 770], steps: 12 }));
  await stage.pointer(30, 140);
  await stage.wait(800);
  await stage.shot("bar", "hover-workspaces");
  await stage.sequence("bar", "workspace-scroll-down", () => stage.click("wheel-down"));
  await stage.sequence("bar", "workspace-scroll-up", () => stage.click("wheel-up"));
  await stage.pointer(30, 139);
  await stage.sequence("bar", "workspace-click-3", () => stage.click());
  await stage.pointer(30, 67);
  await stage.sequence("bar", "workspace-click-1", () => stage.click());
  await reset(stage);
}

async function dashboard(stage) {
  await stage.sequence("dashboard", "open-hover-top-edge", () => stage.pointer(640, 1, { from: CENTER, steps: 12 }), { afterMs: 2000 });
  await stage.shot("dashboard", "tab-dashboard");
  for (const [name, x] of [["media", 560], ["performance", 770], ["weather", 979], ["dashboard", 350]]) {
    await stage.pointer(x, 50, { from: [640, 1], steps: 6 });
    await stage.sequence("dashboard", `tab-${name}`, () => stage.click());
    await stage.shot("dashboard", `tab-${name}-static`);
  }
  await stage.sequence("dashboard", "hover-calendar-day", () => stage.pointer(556, 414, { from: [350, 50], steps: 10 }));
  await stage.sequence("dashboard", "close-leave", () => stage.pointer(640, 700, { from: [556, 414], steps: 12 }), { afterMs: 2000 });
  await stage.sequence("dashboard", "open-ipc", toggle(stage, "dashboard"));
  await stage.sequence("dashboard", "close-ipc", toggle(stage, "dashboard"));
  await reset(stage);
}

async function launcher(stage) {
  const clear = async () => {
    await stage.keys(["ctrl", "a"]);
    await stage.keys(["backspace"]);
  };
  await stage.sequence("launcher", "open-super", () => stage.keys([SUPER]), { afterMs: 2000 });
  await stage.shot("launcher", "apps");
  await stage.sequence("launcher", "hover-item", () => stage.pointer(660, 560, { from: CENTER, steps: 10 }));
  await stage.sequence("launcher", "type-filter", () => stage.type("foot"));
  await stage.shot("launcher", "filtered");
  await clear();
  await stage.sequence("launcher", "prefix-actions", () => stage.type(">"));
  await stage.shot("launcher", "actions");
  for (const [name, text] of [["calc", "calc 2+3*4"], ["scheme", "scheme "], ["variant", "variant "], ["wallpaper", "wallpaper "]]) {
    await clear();
    await stage.sequence("launcher", `prefix-${name}`, () => stage.type(`>${text}`));
    await stage.shot("launcher", name);
  }
  await clear();
  await stage.sequence("launcher", "prefix-special", () => stage.type("@"));
  await stage.shot("launcher", "special");
  await clear();
  await stage.sequence("launcher", "close-escape", () => stage.keys(["esc"]), { afterMs: 2000 });
  await stage.sequence("launcher", "open-ipc", toggle(stage, "launcher"));
  await stage.sequence("launcher", "close-ipc", toggle(stage, "launcher"));
  await reset(stage);
}

async function notifications(stage) {
  const send = (summary, body, extra = "") => () => stage.user(`setsid -f notify-send ${extra} -a Reference '${summary}' '${body}' </dev/null >/dev/null 2>&1`);
  await stage.sequence("notifications", "toast-in", send("Reference notification", "First body line"), { afterMs: 1500 });
  await stage.shot("notifications", "toast-one");
  await stage.sequence("notifications", "toast-second-in", send("Second notification", "Another body", "-A ok=OK -A later=Later"), { afterMs: 1500 });
  await stage.shot("notifications", "toast-two");
  await stage.sequence("notifications", "toast-hover", () => stage.pointer(1100, 80, { from: CENTER, steps: 10 }));
  await stage.shot("notifications", "toast-hovered");
  await stage.sequence("notifications", "toast-expire", () => stage.pointer(...CENTER, { from: [1100, 80], steps: 10 }), { afterMs: 6500 });
  await stage.sequence("notifications", "toast-critical-in", send("Critical notification", "Urgent body", "-u critical"), { afterMs: 1500 });
  await stage.shot("notifications", "toast-critical");
  await stage.sequence("notifications", "history-open-super-n", () => stage.keys([SUPER, "n"]), { afterMs: 2000 });
  await stage.shot("notifications", "history");
  // Cleared while the history is on screen, so the sequence shows the groups leaving.
  await stage.sequence("notifications", "clear", () => stage.user("caelestia shell notifs clear"), { afterMs: 2500 });
  await stage.shot("notifications", "history-cleared");
  await stage.sequence("notifications", "history-close-super-n", () => stage.keys([SUPER, "n"]));
  await stage.sequence("notifications", "history-empty-open", () => stage.keys([SUPER, "n"]));
  await stage.shot("notifications", "history-empty");
  await reset(stage);
}

async function utilities(stage) {
  for (const kind of ["info", "success", "warn", "error"]) {
    await stage.sequence("utilities", `toast-${kind}`, () => stage.user(`caelestia shell toaster ${kind} 'Reference ${kind}' 'Toast message' ${kind === "warn" ? "warning" : kind}`), { afterMs: 1000 });
  }
  await stage.shot("utilities", "toasts");
  await stage.sequence("utilities", "toasts-expire", () => stage.wait(1), { afterMs: 6000 });
  await stage.sequence("utilities", "open", toggle(stage, "utilities"));
  await stage.shot("utilities", "panel");
  await stage.sequence("utilities", "close", toggle(stage, "utilities"));
  await stage.sequence("sidebar", "open", toggle(stage, "sidebar"));
  await stage.shot("sidebar", "panel");
  await stage.sequence("sidebar", "close", toggle(stage, "sidebar"));
  await stage.sequence("border", "show-all-super-k", () => stage.keys([SUPER, "k"]), { afterMs: 2000 });
  await stage.shot("border", "all-panels");
  await stage.sequence("border", "hide-all-super-k", () => stage.keys([SUPER, "k"]));
  await reset(stage);
}

async function osd(stage) {
  // On the empty workspace 2, so no window is under the OSD; reset lets the switch settle.
  await stage.keys([SUPER, "2"]);
  await reset(stage);
  // Region: the OSD's x 1217–1270, y 228–572 (design.md section 12) with about 17 px to spare; restMs 600 is past the longest frame gap (about 310 ms); withinMs 1000 is past the 450 ms opening and short of the 2000 ms stay.
  await stage.sequence("osd", "volume-in", () => stage.user("wpctl set-volume @DEFAULT_AUDIO_SINK@ 0.6"), {
    observe: { shown: { region: { x: 1200, y: 210, w: 80, h: 380 }, windows: [], restMs: 600, withinMs: 1000 } },
  });
  // Long enough after the change to include the hide that follows it.
  await stage.sequence("osd", "volume-change", () => stage.user("wpctl set-volume @DEFAULT_AUDIO_SINK@ 0.3"), { afterMs: 3500 });
  await stage.sequence("osd", "open-ipc", toggle(stage, "osd"));
  await stage.shot("osd", "ipc");
  await stage.sequence("osd", "close-ipc", toggle(stage, "osd"));
  await stage.keys([SUPER, "1"]);
  await reset(stage);
}

async function session(stage) {
  await stage.sequence("session", "open-ctrl-alt-delete", () => stage.keys(["ctrl", "alt", "delete"]));
  await stage.shot("session", "menu");
  await stage.sequence("session", "focus-down", () => stage.keys(["down"]));
  await stage.shot("session", "focus-second");
  await stage.sequence("session", "close-escape", () => stage.keys(["esc"]));
  await stage.sequence("session", "open-bar-power", async () => {
    await stage.pointer(30, 770);
    await stage.click();
  });
  await stage.sequence("session", "close-ipc", toggle(stage, "session"));
  await reset(stage);
}

async function lock(stage) {
  await stage.sequence("lock", "lock-super-l", () => stage.keys([SUPER, "l"]), { afterMs: 2500 });
  await stage.shot("lock", "locked");
  await stage.sequence("lock", "type", () => stage.type("wrong"));
  await stage.shot("lock", "typed");
  await stage.sequence("lock", "wrong-password", () => stage.keys(["ret"]), { afterMs: 3000 });
  await stage.shot("lock", "after-wrong");
  await stage.sequence("lock", "unlock", () => stage.type("ely\n"), { afterMs: 2500 });
  if ((await stage.user("caelestia shell lock isLocked")).trim() !== "false") throw new Error("the lock screen did not unlock with the session user's password");
  await reset(stage);
}

async function background(stage) {
  await stage.sequence("background", "wallpaper-change", () => stage.user(`caelestia wallpaper -f ${WALLPAPERS}/catppuccin-mocha.png`), { afterMs: 3000 });
  await stage.shot("background", "wallpaper-2");
  await stage.sequence("background", "wallpaper-back", () => stage.user(`caelestia wallpaper -f ${WALLPAPERS}/nineish-dark-gray.png`), { afterMs: 3000 });
  await stage.shot("background", "wallpaper-1");
}

/** Walks every surface; the shell must answer IPC. */
export async function captureAll(stage) {
  await stage.user("caelestia shell idleInhibitor enable; setsid -f nm-applet --indicator </dev/null >/dev/null 2>&1");
  await reset(stage);
  await background(stage);
  await windows(stage);
  await bar(stage);
  await dashboard(stage);
  await launcher(stage);
  await notifications(stage);
  await utilities(stage);
  await osd(stage);
  await session(stage);
  await lock(stage);
}
