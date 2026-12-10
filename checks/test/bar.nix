# Boots ely.desktop and checks the frame and sidebar (docs/design.md sections 2.8 and 7): their layers, exclusive zones and pixels, the sidebar's show and hide motion and the popout's opening (1.8 rule 6), the AI entry, workspace slots from real keys, clicks and the wheel with the capsule's switch, the window title, the tray, the clock, volume, network, battery and DND, the popouts, the tray menu's child menus, and real mouse clicks on its entries.
{
  pkgs,
  lib,
  self,
}:
let
  desktop = import ./lib/desktop.nix {
    inherit self;
    user = "alice";
  };
  # A StatusNotifierItem program whose menu has child menus two levels deep and one wider and taller than the screen (docs/design.md 2.10); it prints each entry it runs, SIGUSR1 takes Alpha out of its menu or puts it back, and SIGUSR2 turns Sub off or on 100 ms later.
  trayTest = pkgs.writeShellScript "ely-tray-test" ''
    export QT_QPA_PLATFORM=wayland QT_PLUGIN_PATH=${pkgs.qt6.qtwayland}/lib/qt-6/plugins
    exec ${
      pkgs.python3.withPackages (python: [ python.pyqt6 ])
    }/bin/python3 ${pkgs.writeText "ely-tray-test.py" ''
      import signal
      import sys
      from PyQt6.QtCore import QTimer
      from PyQt6.QtGui import QColor, QIcon, QPixmap
      from PyQt6.QtWidgets import QApplication, QMenu, QSystemTrayIcon

      app = QApplication(sys.argv)
      app.setApplicationName("ely-tray-test")
      app.setQuitOnLastWindowClosed(False)


      def fill(menu, texts):
          for text in texts:
              menu.addAction(text).triggered.connect(lambda _=False, text=text: print(text, flush=True))


      root = QMenu()
      alpha = root.addMenu("Alpha")
      fill(alpha, ["Alpha one", "Alpha two", "Alpha three"])
      fill(alpha.addMenu("Alpha deep"), ["Deep one", "Deep two"])
      fill(root.addMenu("Beta"), ["Beta one", "Beta two"])
      fill(root, ["Gamma"])
      root.addSeparator()
      fill(root, ["Delta"])
      wide = root.addMenu(" ".join(["Wide"] * 60))
      fill(wide, [" ".join(["Wide one"] * 40)])
      sub = wide.addMenu("Sub")
      fill(sub, ["Sub one"])
      fill(wide, [f"Row {n}" for n in range(1, 29)])


      def toggle(*_):
          if alpha.menuAction() in root.actions():
              root.removeAction(alpha.menuAction())
          else:
              root.insertAction(root.actions()[0], alpha.menuAction())
          print(f"entries {len(root.actions())}", flush=True)


      def flip():
          sub.menuAction().setEnabled(not sub.menuAction().isEnabled())
          print(f"sub enabled {sub.menuAction().isEnabled()}", flush=True)


      signal.signal(signal.SIGUSR1, toggle)
      signal.signal(signal.SIGUSR2, lambda *_: QTimer.singleShot(100, flip))
      # Python runs the handler between Qt events; the timer makes sure there are some.
      ticker = QTimer()
      ticker.timeout.connect(lambda: None)
      ticker.start(10)
      pixmap = QPixmap(32, 32)
      pixmap.fill(QColor("#4c8bf5"))
      tray = QSystemTrayIcon(QIcon(pixmap))
      tray.setContextMenu(root)
      tray.show()
      sys.exit(app.exec())
    ''} >/tmp/ely-tray-test.out 2>&1
  '';
in
if pkgs.stdenv.hostPlatform.isLinux then
  pkgs.testers.runNixOSTest {
    name = "bar";
    nodes.machine = {
      imports = [ desktop.node ];
      environment.systemPackages = [
        pkgs.foot
        pkgs.wf-recorder
        pkgs.ffmpeg
        # Installed, as a user would, so its tray icons are in the icon theme.
        pkgs.networkmanagerapplet
      ];
      # The VM has no sound card; a null sink gives the bar a default sink.
      services.pipewire.extraConfig.pipewire."90-ely-test-sink"."context.objects" = [
        {
          factory = "adapter";
          args = {
            "factory.name" = "support.null-audio-sink";
            "node.name" = "ely-test-sink";
            "media.class" = "Audio/Sink";
            "audio.position" = "FL,FR";
          };
        }
      ];
      # ely.desktop runs NetworkManager and UPower; the VM has a wired NIC (eth1) and no battery.
      networking.networkmanager = {
        settings.main.no-auto-default = "*";
        ensureProfiles.profiles.ely-test-wired = {
          connection = {
            id = "ely-test-wired";
            type = "ethernet";
            interface-name = "eth1";
          };
          ipv4 = {
            method = "manual";
            address1 = "192.168.1.1/24";
          };
          ipv6.method = "disabled";
        };
      };
    };
    extraPythonPackages = python: [ python.pillow ];
    testScript = ''
      import re
      import subprocess
      import time
      from typing import Any
      from PIL import Image

      ${desktop.pythonHelpers}
      ${desktop.ipcHelpers (lib.getExe' pkgs.quickshell "qs")}

      TOKENS = json.load(open("${../../design/tokens.json}"))
      STRINGS = json.load(open("${../../shell/strings/zh_CN.json}"))
      WPCTL = "${lib.getExe' pkgs.wireplumber "wpctl"}"
      NMCLI = "${lib.getExe' pkgs.networkmanager "nmcli"}"
      NM_APPLET = "${lib.getExe' pkgs.networkmanagerapplet "nm-applet"}"
      TRAY_TEST = "${trayTest}"
      UPOWER = "${lib.getExe pkgs.upower}"
      FOOT = "${lib.getExe pkgs.foot}"
      SLEEP = "${lib.getExe' pkgs.coreutils "sleep"}"
      NODE = "${lib.getExe pkgs.nodejs}"
      REFERENCE = "${../../tools/lib}/reference.mjs"
      FRAME = TOKENS["size"]["frame"]["thickness"]
      BAR = TOKENS["size"]["bar"]
      BAR_WIDTH = BAR["width"]
      RADIUS = TOKENS["radius"]["frame"]
      MOTION = TOKENS["motion"]
      RECORDING = "/tmp/ely-bar.nut"
      # The row the sidebar's edge is read on, in the empty space between the window title and the clock, and how much of it is recorded.
      EDGE_ROW, EDGE_SPAN = 500, 128
      # How much of a row the popout's right edge is read on, from the sidebar's last column.
      POPOUT_SPAN = 512
      TITLE = "ely-bar-test"
      # A workspace slot with n apps is this high (docs/design.md section 7).
      SLOT = BAR["workspaceSlot"]
      APP_STEP = TOKENS["size"]["icon"]["sm"] + TOKENS["space"]["xs"]
      PAD = (BAR_WIDTH - 2 * FRAME - BAR["workspaceActive"]) / 2
      MODES = {STRINGS[f"common.ai.mode.{mode}"]: "cloud" if mode == "cloud" else "memory" for mode in ["local", "cloud", "none"]}

      def rgb(name):
          value = TOKENS["color"][name]
          return tuple(int(value[i:i + 2], 16) for i in (1, 3, 5))

      BG, FOCUS, DANGER = rgb("bg"), rgb("focus"), rgb("danger")

      def near(pixel, color):
          return all(abs(pixel[i] - color[i]) <= 2 for i in range(3))

      def screen_state(output):
          screens = json.loads(output)
          assert len(screens) == 1, screens
          return screens[0]

      def wait_bar(predicate):
          state = screen_state(wait_ipc(lambda output: predicate(screen_state(output)), "bar", "state"))
          machine.log(f"bar: {json.dumps(state, ensure_ascii=False)}")
          return state

      def bar_state():
          return screen_state(ipc("bar", "state"))

      def active_workspace(state):
          active = [slot["id"] for slot in state["workspaces"]["slots"] if slot["kind"] == "active"]
          assert len(active) <= 1, state["workspaces"]
          return active[0] if active else None

      # Once its edges have arrived the capsule covers the active slot exactly.
      def capsule_settled(state):
          active = [slot for slot in state["workspaces"]["slots"] if slot["kind"] == "active"]
          return len(active) == 1 and state["workspaces"]["capsule"] == {"visible": True, "y": active[0]["y"], "height": active[0]["height"], "width": BAR["workspaceActive"], "settled": True}

      def shell_log():
          return machine.succeed(user_shell(qs_line("log", "--no-color")))

      def popout_closed(state):
          return state["popout"]["engaged"] is False and state["popout"]["item"] == ""

      def monitor():
          monitors = json.loads(machine.succeed(user_shell("hyprctl -i 0 -j monitors")))
          assert len(monitors) == 1, monitors
          return monitors[0]

      def wait_reserved(left):
          wait_json("hyprctl -i 0 -j monitors", lambda monitors: [m["reserved"] for m in monitors] == [[left, FRAME, FRAME, FRAME]])

      def layer_namespaces():
          layers = json.loads(machine.succeed(user_shell("hyprctl -i 0 -j layers")))
          return [layer["namespace"] for screen in layers.values() for level in screen["levels"].values() for layer in level]

      def screenshot(name):
          path = os.path.join(os.environ["TMPDIR"], f"{name}.png")
          machine.screenshot(path)
          return Image.open(path).convert("RGB")

      # A pixel at logical (x, y).
      def pixel(picture, x, y):
          scale = monitor()["scale"]
          return picture.getpixel((round(x * scale), round(y * scale)))

      def darker(a, b):
          return all(x <= y for x, y in zip(a, b)) and sum(a) < sum(b)

      # One recording (the VM's scale is 1) of the screen area `geometry` ("x,y wxh") from 300 ms before `action` until `seconds` after it: framemd5 text and each frame's first column (`column`) or first row as RGB pixels.
      def record(geometry, action, seconds, column=False):
          machine.succeed(user_shell(f"rm -f {RECORDING}; setsid -f wf-recorder -D -y -c rawvideo -g '{geometry}' -f {RECORDING} >{RECORDING}.log 2>&1 </dev/null"))
          time.sleep(0.3)
          action()
          time.sleep(seconds)
          md5 = machine.succeed(user_shell(f"pkill -INT -x wf-recorder; while pgrep -x wf-recorder >/dev/null; do sleep 0.05; done; cat {RECORDING}.log >&2; ffmpeg -v error -i {RECORDING} -fps_mode passthrough -f framemd5 -"))
          frames = sum(1 for line in md5.splitlines() if line.startswith("0,"))
          width, height = (int(n) for n in geometry.split()[1].split("x"))
          crop = f"1:{height}:0:0" if column else f"{width}:1:0:0"
          written = int(machine.succeed(user_shell(f"ffmpeg -v error -y -i {RECORDING} -fps_mode passthrough -vf crop={crop} -f rawvideo -pix_fmt rgb24 {RECORDING}.rgb; wc -c <{RECORDING}.rgb")))
          # The bytes come through the shared directory: a text dump on the command output arrived short (TASKS.md T27).
          machine.copy_from_machine(f"{RECORDING}.rgb", "recording")
          copied = os.path.join(machine.out_dir, "recording", os.path.basename(f"{RECORDING}.rgb"))
          with open(copied, "rb") as file:
              values = file.read()
          os.remove(copied)
          os.rmdir(os.path.dirname(copied))
          size = height if column else width
          # The packet sizes and the decoded byte count tell a short recording from a short transfer.
          assert len(values) == frames * size * 3, (len(values), written, frames, sorted({line.split(",")[4].strip() for line in md5.splitlines() if line.startswith("0,")}))
          machine.succeed(f"rm -f {RECORDING} {RECORDING}.log {RECORDING}.rgb")
          return {"md5": md5, "pixels": [[tuple(values[(f * size + i) * 3:(f * size + i) * 3 + 3]) for i in range(size)] for f in range(frames)]}

      # The farthest pixel of a row's run of color.bg from its start, on each frame (design.md 1.8, measuring the edge).
      def edges(recording):
          result = []
          for row in recording["pixels"]:
              x = 0
              while x < len(row) and near(row[x], BG):
                  x += 1
              result.append(x - 1)
          return {"md5": recording["md5"], "edges": result}

      # One recording of `bar toggle`: the screen row EDGE_ROW from 300 ms before the toggle until 1500 ms after it.
      def record_toggle():
          def toggle():
              # At the lowest priority, the IPC client and su take less of the VM's CPU from the shell and the compositor while the motion starts.
              output = machine.succeed(f"nice -n 19 {ipc_command('bar', 'toggle')}")
              assert output == "", repr(output)
          return edges(record(f"0,{EDGE_ROW} {EDGE_SPAN}x2", toggle, 1.5))

      # Judges recordings of one action by design.md 1.8 rule 6 with tools/lib/reference.mjs, on the driver's side; `ranges` names its export.
      def judge(recordings, token, rebound, ranges, travel):
          motion = {"curve": MOTION["curve"][token], "ms": MOTION["duration"][token]}
          if rebound:
              motion["rebound"] = {"nudgePx": MOTION["distance"]["nudge"], "ms": MOTION["duration"]["fast"], "curve": MOTION["curve"]["decelerate"]}
          script = (
              f"const r = await import({json.dumps(REFERENCE)});"
              "const input = JSON.parse(require('node:fs').readFileSync(0, 'utf8'));"
              "const recordings = input.recordings.map(({ md5, edges }) => r.framesFromMd5(md5).map((frame, i) => ({ ms: frame.ms, edge: edges[i] })));"
              "const motion = r.tokenMotion(input.motion);"
              "console.log(JSON.stringify(recordings));"
              "console.log(JSON.stringify(r.judgeMotion(recordings, { ...r[input.ranges], peakOver: motion.peakOver, predicted: r.predictMotion(motion, input.travel) })));"
          )
          result = subprocess.run([NODE, "--input-type=commonjs", "-e", f"(async () => {{ {script} }})().catch((error) => {{ console.error(error); process.exit(1); }})"], input=json.dumps({"recordings": recordings, "motion": motion, "ranges": ranges, "travel": travel}), capture_output=True, text=True)
          lines = result.stdout.splitlines()
          for frames in json.loads(lines[0]) if result.returncode == 0 else []:
              machine.log(f"{token}: {[(frame['ms'], frame['edge']) for frame in frames]}")
          # Fewer than five usable recordings is an error of the judge, reported like a failed check.
          return json.loads(lines[1]) if result.returncode == 0 else {"failures": [result.stderr.strip()], "excluded": None}

      # D20: a recording's token settle is logged only; tools/lib/bar-motion.test.mjs asserts it on the edges' own motion.
      def judged(result):
          return [failure for failure in result["failures"] if failure != "token settle"] == []

      # A real pointer: the VM's USB tablet, driven through QMP with absolute coordinates (0–0x7fff across the screen).
      # QMPSession.send declares its arguments as dict[str, str], but input-send-event takes a list of events.
      def send_events(events):
          qmp = machine.qmp_client
          assert qmp is not None
          arguments: Any = {"events": events}
          qmp.send("input-send-event", arguments)

      def pointer_to(rect, screen=None):
          screen = screen or monitor()
          x = (rect["x"] + rect["width"] / 2) * screen["scale"]
          y = (rect["y"] + rect["height"] / 2) * screen["scale"]
          events = [{"type": "abs", "data": {"axis": axis, "value": round(position / size * 0x7FFF)}} for axis, position, size in [("x", x, screen["width"]), ("y", y, screen["height"])]]
          send_events(events)

      # The desktop's middle, away from the sidebar; waits until no popout is left.
      def pointer_away():
          pointer_to({"x": 640, "y": 400, "width": 0, "height": 0})
          return wait_bar(popout_closed)

      def press(button):
          for down in [True, False]:
              send_events([{"type": "btn", "data": {"down": down, "button": button}}])

      def click(rect):
          pointer_to(rect)
          press("left")

      def volume_set(*args):
          machine.succeed(user_shell(" ".join([WPCTL, *args])))

      start_all()
      wait_for_shell(machine)

      with subtest("The ely-bar layers reserve the sidebar on the left and the frame on the other edges (B1)"):
          layers = wait_json("hyprctl -i 0 -j layers", lambda layers: sum(layer["namespace"] == "ely-bar" for screen in layers.values() for level in screen["levels"].values() for layer in level) == 8)
          machine.log(json.dumps(layers))
          machine.log(json.dumps(monitor()))
          assert monitor()["scale"] == 1, monitor()
          wait_reserved(BAR_WIDTH)
          state = wait_bar(lambda state: state["edge"] == BAR_WIDTH)
          assert state["input"] == {"x": 0, "y": 0, "width": BAR_WIDTH, "height": monitor()["height"]}, state["input"]
          for name, rect in state["rects"].items():
              assert rect["x"] >= FRAME and rect["x"] + rect["width"] <= BAR_WIDTH - FRAME and rect["y"] >= FRAME and rect["y"] + rect["height"] <= monitor()["height"] - FRAME, (name, rect)

      with subtest("The frame is opaque color.bg with a rounded inner edge and a shadow on the desktop; inside it the paused wallpaper shows (B1, B2, B3, W2)"):
          ipc_void("background", "toggle")
          pointer_to({"x": 640, "y": 400, "width": 0, "height": 0})
          time.sleep(1)
          shown = screenshot("shown")
          ipc_void("bar", "toggle")
          wait_reserved(FRAME)
          # The hidden sidebar leaves only the frame, which takes no input.
          assert wait_bar(lambda state: state["edge"] == FRAME)["input"]["width"] == 0
          hidden = screenshot("hidden")
          ipc_void("bar", "toggle")
          wait_bar(lambda state: state["edge"] == BAR_WIDTH)
          ipc_void("background", "toggle")
          points = {name: (pixel(shown, x, y), pixel(hidden, x, y)) for name, (x, y) in {"sidebar": (30, 400), "top": (640, 5), "right": (1275, 400), "bottom": (640, 795), "corner": (65, 15), "arc": (BAR_WIDTH + RADIUS, FRAME + RADIUS), "shade": (62, 400), "clear": (80, 400), "middle": (600, 400)}.items()}
          machine.log(f"frame pixels (shown, hidden): {points}")
          for name in ["sidebar", "top", "right", "bottom", "corner"]:
              assert points[name][0] == BG, (name, points[name])
          for name in ["top", "right", "bottom"]:
              assert points[name][1] == BG, (name, points[name])
          assert points["arc"][0] == points["arc"][1], points["arc"]
          assert darker(points["shade"][0], points["middle"][0]) and darker(points["shade"][0], points["shade"][1]), points
          assert points["clear"][0] == points["clear"][1], points
          # W2: inside the frame and clear of the shadow and the corners, the shown sidebar changes no wallpaper pixel.
          inside = (BAR_WIDTH + RADIUS, FRAME + RADIUS, monitor()["width"] - FRAME - RADIUS, monitor()["height"] - FRAME - RADIUS)
          assert shown.crop(inside).tobytes() == hidden.crop(inside).tobytes(), inside

      with subtest("bar toggle grows the sidebar from the left with drawerIn and shrinks it with drawerOut and the rebound (B13)"):
          # The VM's display offers 1280x800 only at 75 Hz, faster than its software rendering draws a frame, so motion is recorded at 60 Hz.
          lua = 'hl.monitor({ output = "%s", mode = "1280x800@60", position = "0x0", scale = "1" })' % monitor()["name"]
          machine.log(machine.succeed(user_shell(f"hyprctl -i 0 eval {shlex.quote(lua)}")))
          wait_json("hyprctl -i 0 -j monitors", lambda monitors: [round(m["refreshRate"]) for m in monitors] == [60])
          ipc_void("background", "toggle")
          opening, closing = [], []
          for _ in range(14):
              closing.append(record_toggle())
              wait_bar(lambda state: state["edge"] == FRAME)
              opening.append(record_toggle())
              wait_bar(lambda state: state["edge"] == BAR_WIDTH)
          ipc_void("background", "toggle")
          results = {}
          for name, recordings, token, rebound, ranges, ends in [("open", opening, "drawerIn", False, "OPEN", (FRAME - 1, BAR_WIDTH - 1)), ("close", closing, "drawerOut", True, "CLOSE", (BAR_WIDTH - 1, FRAME - 1))]:
              for recording in recordings:
                  assert (recording["edges"][0], recording["edges"][-1]) == ends, (name, recording["edges"])
              result = judge(recordings, token, rebound, ranges, BAR_WIDTH - FRAME)
              machine.log(f"{name}: excluded {result['excluded']}, failures {result['failures']}")
              results[name] = result
          assert all(judged(result) for result in results.values()), results

      with subtest("The AI entry stacks the mark, the mode's icon and the mode's name one character per line (B4)"):
          state = wait_bar(lambda state: state["edge"] == BAR_WIDTH)
          assert state["ai"]["label"] in MODES and state["ai"]["glyph"] == MODES[state["ai"]["label"]], state["ai"]

      with subtest("Without windows the title is bar.window.empty, five empty slots follow the active first one, and no battery item shows (B5)"):
          state = wait_bar(lambda state: state["title"] == STRINGS["bar.window.empty"] and active_workspace(state) == 1 and capsule_settled(state))
          assert [(slot["id"], slot["kind"], slot["apps"], slot["height"]) for slot in state["workspaces"]["slots"]] == [(1, "active", [], SLOT)] + [(n, "empty", [], SLOT) for n in range(2, 6)], state["workspaces"]
          assert state["workspaces"]["slots"][0]["y"] == PAD, state["workspaces"]
          devices = machine.succeed(f"{UPOWER} -e").split()
          machine.log(f"upower devices: {devices}")
          assert not any("battery" in device for device in devices), devices
          wait_bar(lambda state: state["status"]["battery"]["visible"] is False)

      with subtest("Real workspace keys move the active workspace"):
          machine.send_key("meta_l-2")
          wait_bar(lambda state: active_workspace(state) == 2 and capsule_settled(state))
          machine.send_key("meta_l-1")
          wait_bar(lambda state: active_workspace(state) == 1 and [slot["kind"] for slot in state["workspaces"]["slots"]] == ["active"] + ["empty"] * 4)

      with subtest("A window's title shows while it is focused and its app's icon in its slot; an empty workspace shows bar.window.empty (B5, B7)"):
          # A shell would set its own title; sleep keeps the one given.
          dispatch(f'hl.dsp.exec_cmd("{FOOT} --title={TITLE} {SLEEP} infinity")')
          window = wait_json("hyprctl -i 0 -j activewindow", lambda window: window.get("class") == "foot" and window["title"] == TITLE)
          state = wait_bar(lambda state: state["title"] == window["title"] and capsule_settled(state) and state["workspaces"]["slots"][0]["apps"] == ["foot"])
          assert state["workspaces"]["slots"][0]["height"] == SLOT + APP_STEP, state["workspaces"]
          title = state["rects"]["title"]
          assert title["x"] >= 0 and title["x"] + title["width"] <= BAR_WIDTH, title
          machine.send_key("meta_l-2")
          state = wait_bar(lambda state: state["title"] == STRINGS["bar.window.empty"] and active_workspace(state) == 2 and capsule_settled(state))
          assert state["workspaces"]["slots"][0]["kind"] == "occupied", state["workspaces"]

      with subtest("The wheel over the workspaces moves to the neighbouring workspace"):
          pointer_to(state["rects"]["workspaces"])
          press("wheel-up")
          wait_bar(lambda state: active_workspace(state) == 1 and state["title"] == TITLE and capsule_settled(state))

      with subtest("Clicking an empty slot switches to it; the capsule's leading edge leaves first and it lengthens on the way (B5, B6)"):
          # Empty workspace 2 to empty slot 4: both slots are SLOT high, so any extra length is the stretch (design.md 7, B6).
          machine.send_key("meta_l-2")
          wait_bar(lambda state: active_workspace(state) == 2 and capsule_settled(state))
          state = pointer_away()
          workspaces = state["rects"]["workspaces"]
          slot = state["workspaces"]["slots"][3]
          assert [state["workspaces"]["slots"][i]["height"] for i in (1, 3)] == [SLOT, SLOT], state["workspaces"]
          # A column inside the capsule's left side, clear of the marks in the middle.
          x = workspaces["x"] + PAD + 4
          height = workspaces["height"] + workspaces["height"] % 2
          recording = record(f"{round(x)},{round(workspaces['y'])} 2x{round(height)}", lambda: click({"x": workspaces["x"], "y": workspaces["y"] + slot["y"], "width": workspaces["width"], "height": slot["height"]}), 1.5, column=True)
          lengths = [sum(near(p, FOCUS) for p in column) for column in recording["pixels"]]
          machine.log(f"capsule lengths: {lengths}")
          state = wait_bar(lambda state: active_workspace(state) == 4 and capsule_settled(state))
          # The token motion peaks 16 px over SLOT on this two-slot move; a quarter slot leaves room for dropped frames.
          assert lengths[0] == lengths[-1] and max(lengths) > lengths[0] + SLOT / 4, lengths
          machine.send_key("meta_l-1")
          wait_bar(lambda state: active_workspace(state) == 1 and capsule_settled(state))

      with subtest("The clock shows the VM's hour and minute in two lines (B9)"):
          assert STRINGS["common.format.hour"] == "HH" and STRINGS["common.format.minute"] == "mm"
          date = "date '+%H %M'"

          def clock_matches(output):
              before, state, after = output.split("\n")[:3]
              return before == after and screen_state(state)["clock"] == before.split()

          output = wait_for_output(machine, user_shell(f"{date}; {ipc_line('bar', 'state')}; {date}"), clock_matches)
          machine.log(output)

      with subtest("Volume and mute changes reach the status area"):
          machine.wait_until_succeeds(user_shell(f"{WPCTL} inspect @DEFAULT_AUDIO_SINK@"), timeout=60)
          volume_set("set-mute", "@DEFAULT_AUDIO_SINK@", "0")
          for value, percent, glyph in [("0.3", 30, "volume_down"), ("0.8", 80, "volume_up"), ("0", 0, "volume_mute")]:
              volume_set("set-volume", "@DEFAULT_AUDIO_SINK@", value)
              wait_bar(lambda state: state["status"]["volume"] == {"ready": True, "percent": percent, "muted": False, "glyph": glyph, "tooltip": STRINGS["bar.volume.tooltip"].replace("{percent}", str(percent))})
          volume_set("set-volume", "@DEFAULT_AUDIO_SINK@", "0.5")
          volume_set("set-mute", "@DEFAULT_AUDIO_SINK@", "1")
          wait_bar(lambda state: state["status"]["volume"] == {"ready": True, "percent": 50, "muted": True, "glyph": "volume_off", "tooltip": STRINGS["bar.volume.muted.tooltip"]})
          volume_set("set-mute", "@DEFAULT_AUDIO_SINK@", "0")
          state = wait_bar(lambda state: state["status"]["volume"]["glyph"] == "volume_down")

      with subtest("The wheel over the volume icon steps the volume by 5%"):
          pointer_away()
          pointer_to(state["rects"]["volume"])
          press("wheel-up")
          wait_bar(lambda state: state["status"]["volume"]["percent"] == 55)
          output = machine.succeed(user_shell(f"{WPCTL} get-volume @DEFAULT_AUDIO_SINK@"))
          assert output == "Volume: 0.55\n", repr(output)

      with subtest("Hovering the volume icon opens its popout with the volume's text on its own surface (B10)"):
          state = wait_bar(lambda state: state["popout"]["shown"] is True and state["popout"]["item"] == "volume")
          # The shell's own clock: from the pointer reaching the icon to the popout opening.
          assert state["popout"]["wait"] >= MOTION["duration"]["tooltipDelay"], state["popout"]
          assert state["popout"]["text"] == STRINGS["bar.volume.tooltip"].replace("{percent}", "55"), state["popout"]
          volume = state["rects"]["volume"]
          assert abs(state["popout"]["rect"]["y"] + state["popout"]["rect"]["height"] / 2 - (volume["y"] + volume["height"] / 2)) <= 1 or state["popout"]["rect"]["y"] + state["popout"]["rect"]["height"] == monitor()["height"] - FRAME - 2 * RADIUS, state["popout"]
          assert "ely-bar-popout" in layer_namespaces(), layer_namespaces()
          pointer_away()

      with subtest("Disconnecting the network shows it as not connected, reconnecting as wired"):
          wired = {"kind": "wired", "glyph": "lan", "tooltip": STRINGS["bar.network.ethernet.tooltip"]}
          wait_bar(lambda state: state["status"]["network"] == wired)
          machine.succeed(f"{NMCLI} device disconnect eth1")
          wait_bar(lambda state: state["status"]["network"] == {"kind": "none", "glyph": "wifi_off", "tooltip": STRINGS["bar.network.disconnected.tooltip"]})
          machine.succeed(f"{NMCLI} connection up ely-test-wired")
          wait_bar(lambda state: state["status"]["network"] == wired)

      with subtest("Clicking the AI entry and the status area with the mouse opens the AI panel and the control center"):
          state = wait_bar(lambda state: state["ai"]["active"] is False)
          click(state["rects"]["ai"])
          wait_ipc(lambda open: open == "true", "bar", "aiPanelOpen")
          wait_bar(lambda state: state["ai"]["active"] is True)
          click(state["rects"]["ai"])
          wait_ipc(lambda open: open == "false", "bar", "aiPanelOpen")
          click(state["rects"]["status"])
          wait_ipc(lambda open: open == "true", "bar", "controlCenterOpen")
          click(state["rects"]["status"])
          wait_ipc(lambda open: open == "false", "bar", "controlCenterOpen")
          # The clock also opens the control center, and then shows the open background like the status area.
          click(state["rects"]["clock"])
          wait_ipc(lambda open: open == "true", "bar", "controlCenterOpen")
          wait_bar(lambda state: state["clockActive"] is True and state["statusActive"] is True)
          click(state["rects"]["clock"])
          wait_ipc(lambda open: open == "false", "bar", "controlCenterOpen")
          wait_bar(lambda state: state["clockActive"] is False and state["statusActive"] is False)
          pointer_away()

      with subtest("A StatusNotifierItem program adds one tray icon (B8)"):
          dispatch(f'hl.dsp.exec_cmd("{NM_APPLET} --indicator")')
          state = wait_bar(lambda state: len(state["tray"]) == 1)

      with subtest("The window popout shows the title and a live preview; it moves to the tray without closing (B11)"):
          state = wait_bar(lambda state: active_workspace(state) == 1 and state["title"] == TITLE)
          pointer_to(state["rects"]["title"])
          state = wait_bar(lambda state: state["popout"]["shown"] is True and state["popout"]["item"] == "window" and state["popout"]["preview"]["live"] is True and state["popout"]["rect"]["width"] == BAR["popoutPreview"] + 2 * TOKENS["space"]["lg"])
          assert state["popout"]["text"] == json.loads(machine.succeed(user_shell("hyprctl -i 0 -j activewindow")))["title"], state["popout"]
          time.sleep(1)
          preview = state["popout"]["preview"]
          box = tuple(round(v) for v in (preview["x"], preview["y"], preview["x"] + preview["width"], preview["y"] + preview["height"]))
          colors = screenshot("preview").crop(box).getcolors(maxcolors=1 << 20)
          machine.log(f"preview {box}: {len(colors)} colours")
          assert len(colors) > 1, box
          pointer_to(state["tray"][0])
          seen = []
          while not seen or seen[-1][1] != "tray":
              popout = bar_state()["popout"]
              seen.append((popout["shown"], popout["item"]))
              assert len(seen) < 200, seen
          machine.log(f"popout while moving: {seen}")
          assert all(shown for shown, _ in seen), seen
          # Settled on the tray item, the popout does not resize again.
          time.sleep(1)
          resizes = shell_log().count("bar: popout resizing")
          time.sleep(1)
          assert shell_log().count("bar: popout resizing") == resizes, resizes
          pointer_away()

      with subtest("The popout opens from the sidebar's edge with popout (B11)"):
          # On an empty workspace: foot's background (#242424) is within near() of color.bg and would hide the edge.
          machine.send_key("meta_l-2")
          wait_bar(lambda state: active_workspace(state) == 2 and capsule_settled(state))
          ipc_void("background", "toggle")
          ai = bar_state()["rects"]["ai"]
          pointer_to(ai)
          state = wait_bar(lambda state: state["popout"]["shown"] is True and state["popout"]["item"] == "ai")
          popout_row = state["popout"]["rect"]["y"] + TOKENS["space"]["lg"] // 2
          pointer_away()
          recordings = []
          # As for bar toggle: more than rule 6's 5, so frame gaps from a busy host leave enough.
          for _ in range(14):
              recordings.append(edges(record(f"{BAR_WIDTH - 1},{popout_row} {POPOUT_SPAN}x2", lambda: pointer_to(ai), MOTION["duration"]["tooltipDelay"] / 1000 + 1.2)))
              pointer_away()
          ipc_void("background", "toggle")
          machine.send_key("meta_l-1")
          wait_bar(lambda state: active_workspace(state) == 1 and capsule_settled(state))
          final = recordings[0]["edges"][-1]
          for recording in recordings:
              assert (recording["edges"][0], recording["edges"][-1]) == (0, final), recording["edges"]
          result = judge(recordings, "popout", False, "POPOUT", final)
          machine.log(f"popout: excluded {result['excluded']}, failures {result['failures']}")
          assert judged(result), result

      with subtest("A tray program's exit removes its icon and its place (B8)"):
          machine.succeed("pkill -f nm-applet")
          state = wait_bar(lambda state: state["tray"] == [])
          assert state["rects"]["tray"]["height"] == 0, state["rects"]["tray"]

      MENU_OPEN, MENU_CLOSE = MOTION["duration"]["menuOpenDelay"], MOTION["duration"]["menuCloseDelay"]
      CARD_PAD = TOKENS["space"]["sm"]

      def centre(rect):
          return (rect["x"] + rect["width"] / 2, rect["y"] + rect["height"] / 2)

      # A pointer at (x, y), with the screen read once for a path of several moves.
      def pointer_at(point, screen):
          pointer_to({"x": point[0], "y": point[1], "width": 0, "height": 0}, screen)

      # On a timeout the shell's own log, the compositor's surfaces and the pointer go to the test's log, as the journal on the console drops lines.
      def tray_menu(predicate):
          try:
              return wait_bar(lambda state: state["popout"]["item"] == "tray" and predicate(state["popout"]["menu"]))["popout"]["menu"]
          except Exception:
              machine.log(shell_log()[-20000:])
              machine.log(machine.succeed(user_shell("hyprctl -i 0 -j layers; hyprctl -i 0 -j clients; hyprctl -i 0 cursorpos; cat /tmp/ely-tray-test.out")))
              raise

      # The drawer at its full width, so the pointer can go on to the menu without leaving the popout.
      def tray_menu_shown(screen):
          pointer_to(bar_state()["tray"][0], screen)
          state = wait_bar(lambda state: state["popout"]["shown"] is True and state["popout"]["item"] == "tray" and len(state["popout"]["menu"]["entries"]) == 6 and state["popout"]["rect"]["width"] == state["popout"]["menu"]["entries"][0]["width"] + 2 * TOKENS["space"]["lg"])
          return state["popout"]["menu"]

      with subtest("A tray program's menu shows in the popout; an entry with children opens them beside it after menuOpenDelay and closes them after menuCloseDelay (T27b)"):
          dispatch(f'hl.dsp.exec_cmd("{TRAY_TEST}")')
          wait_bar(lambda state: len(state["tray"]) == 1)
          screen = monitor()
          menu = tray_menu_shown(screen)
          assert [(entry["text"], entry["separator"], entry["children"]) for entry in menu["entries"]] == [("Alpha", False, True), ("Beta", False, True), ("Gamma", False, False), ("", True, False), ("Delta", False, False), (" ".join(["Wide"] * 60), False, True)], menu["entries"]
          alpha, beta, gamma = menu["entries"][:3]
          pointer_to(alpha, screen)
          menu = tray_menu(lambda menu: menu["opened"] == 0 and menu["child"] is not None and len(menu["child"]["entries"]) == 4)
          machine.log(f"tray menu: {json.dumps(menu)}")
          assert menu["openedAfter"] >= MENU_OPEN, menu

          # On the drawer's right edge, its first entry level with Alpha; the card takes its place once its size is known.
          def placed(state):
              menu, popout = state["popout"]["menu"], state["popout"]["rect"]
              return menu["child"] is not None and abs(menu["card"]["x"] - (popout["x"] + popout["width"])) < 0.5 and abs(menu["child"]["entries"][0]["y"] - alpha["y"]) < 0.5

          try:
              wait_bar(placed)
          except Exception:
              machine.log(json.dumps(bar_state()["popout"]))
              raise
          pointer_to(gamma, screen)
          menu = tray_menu(lambda menu: menu["opened"] == -1)
          assert menu["closedAfter"] >= MENU_CLOSE, menu
          pointer_to(alpha, screen)
          tray_menu(lambda menu: menu["opened"] == 0)
          # Back on the entry before menuCloseDelay: the child menu stays.
          pointer_to(gamma, screen)
          pointer_to(alpha, screen)
          time.sleep(MENU_CLOSE / 1000 + 0.3)
          assert bar_state()["popout"]["menu"]["opened"] == 0, bar_state()["popout"]["menu"]

      with subtest("Across the safe triangle the child menu stays and Beta, passed on the way, does not open; straight down to Beta it does (T27b)"):
          menu = bar_state()["popout"]["menu"]
          card = menu["card"]
          apex = centre(alpha)
          # A point over Beta inside the triangle from Alpha's middle to the child menu's left side.
          y = beta["y"] + beta["height"] / 2
          low = apex[0] + (y - apex[1]) * (card["x"] - apex[0]) / (card["y"] + card["height"] - apex[1])
          over = ((low + min(beta["x"] + beta["width"], card["x"])) / 2, y)
          assert low < over[0] < beta["x"] + beta["width"], (low, over, beta, card)
          for t in [0.25, 0.5, 0.75, 1]:
              pointer_at((apex[0] + t * (over[0] - apex[0]), apex[1] + t * (over[1] - apex[1])), screen)
              time.sleep(0.05)
          time.sleep((MENU_OPEN + MENU_CLOSE) / 1000 + 0.2)
          menu = bar_state()["popout"]["menu"]
          assert menu["opened"] == 0, menu
          target = centre(menu["child"]["entries"][2])
          for t in [0.5, 1]:
              pointer_at((over[0] + t * (target[0] - over[0]), over[1] + t * (target[1] - over[1])), screen)
              time.sleep(0.05)
          menu = tray_menu(lambda menu: menu["child"] is not None and menu["child"]["selected"] == 2)
          assert menu["opened"] == 0, menu
          assert "tray menu opening Beta" not in shell_log()
          pointer_at(apex, screen)
          time.sleep(0.1)
          pointer_to(beta, screen)
          menu = tray_menu(lambda menu: menu["opened"] == 1)
          machine.log(f"tray menu after Beta: {json.dumps(menu)}")
          assert menu["openedAfter"] >= MENU_OPEN and menu["closedAfter"] >= MENU_CLOSE, menu

      with subtest("Leaving the whole popout closes the open child menu after menuCloseDelay, then the popout (T27b)"):
          start = len(shell_log())
          pointer_away()
          log = shell_log()[start:]
          closing = re.findall(r"tray menu closing Beta ([0-9]+) ms after the pointer left it", log)
          assert closing and int(closing[0]) >= MENU_CLOSE, log[-3000:]
          assert log.index("tray menu closing Beta") < log.index("popout closing from tray"), log[-3000:]

      with subtest("When the program drops an entry, an open child menu does not move to the entry that takes its index (T27b)"):
          menu = tray_menu_shown(screen)
          pointer_to(menu["entries"][1], screen)
          tray_menu(lambda menu: menu["opened"] == 1 and menu["child"] is not None)
          machine.succeed("pkill -USR1 -f ely-tray-test")
          menu = tray_menu(lambda menu: len(menu["entries"]) == 5)
          machine.log(f"tray menu without Alpha: {json.dumps(menu)}")
          assert menu["opened"] == -1 or (menu["entries"][menu["opened"]]["text"] == "Beta" and menu["child"]["entries"][0]["text"] == "Beta one"), menu
          machine.succeed("pkill -USR1 -f ely-tray-test")
          tray_menu(lambda menu: len(menu["entries"]) == 6 and menu["entries"][0]["text"] == "Alpha")

      with subtest("A click on an entry with children opens them and gives the menu the keys: arrows, Enter, Left and Esc move, open and close (T27b)"):
          pointer_away()
          menu = tray_menu_shown(screen)
          click(menu["entries"][0])
          wait_bar(lambda state: state["popout"]["menu"]["opened"] == 0 and state["popout"]["focus"] is True)
          for key, check in [
              ("left", lambda menu: menu["opened"] == -1 and menu["selected"] == 0),
              ("right", lambda menu: menu["opened"] == 0 and menu["child"]["selected"] == 0),
              ("down", lambda menu: menu["opened"] == 0 and menu["child"]["selected"] == 1),
              ("esc", lambda menu: menu["opened"] == -1 and menu["selected"] == 0),
              ("down", lambda menu: menu["opened"] == -1 and menu["selected"] == 1),
              ("ret", lambda menu: menu["opened"] == 1 and menu["child"]["selected"] == 0),
          ]:
              machine.send_key(key)
              tray_menu(check)
          # A click on another entry with children switches at once.
          click(menu["entries"][0])
          menu = tray_menu(lambda menu: menu["opened"] == 0)
          assert menu["openedAfter"] == 0 and menu["closedAfter"] == 0, menu
          assert bar_state()["popout"]["keyed"] is True
          # Other contents in the popout give the keys back.
          pointer_to(bar_state()["rects"]["volume"], screen)
          state = wait_bar(lambda state: state["popout"]["item"] == "volume")
          assert state["popout"]["keyed"] is False, state["popout"]

      with subtest("A right click on the tray icon opens its menu without tooltipDelay (T27b)"):
          pointer_away()
          pointer_to(bar_state()["tray"][0], screen)
          time.sleep(0.05)
          press("right")
          state = wait_bar(lambda state: state["popout"]["shown"] is True and state["popout"]["item"] == "tray")
          assert state["popout"]["wait"] < MOTION["duration"]["tooltipDelay"], state["popout"]
          assert "asks for its menu" in shell_log()

      with subtest("A menu past its room is capped: the first level at a preview's width, a child menu at the screen; it scrolls, a scroll during menuOpenDelay re-reads the entry under the pointer, and a key-opened menu shows its first entry (T27b)"):
          pointer_away()
          menu = tray_menu_shown(screen)
          width, height = screen["width"] / screen["scale"], screen["height"] / screen["scale"]
          rect = bar_state()["popout"]["rect"]
          wide = menu["entries"][5]
          assert wide["width"] == BAR["popoutPreview"] and rect["x"] + rect["width"] <= width, (wide, rect)
          click(wide)
          menu = tray_menu(lambda menu: menu["opened"] == 5 and menu["child"] is not None and len(menu["child"]["entries"]) == 30 and menu["card"]["width"] == width and menu["card"]["height"] == height)
          card, long = menu["card"], menu["child"]["entries"][0]
          assert (card["x"], card["y"]) == (0, 0), card
          assert abs(long["x"] - CARD_PAD) < 0.5 and abs(long["x"] + long["width"] - (width - CARD_PAD)) < 0.5, long
          sub = menu["child"]["entries"][1]
          assert sub["text"] == "Sub" and sub["children"] is True, sub
          # Sub turns off 100 ms after the signal, inside menuOpenDelay from the pointer's arrival: the waiting entry is read again when it is due.
          start = len(shell_log())
          machine.succeed("pkill -USR2 -f ely-tray-test")
          pointer_to(sub, screen)
          wait_for_output(machine, "cat /tmp/ely-tray-test.out", lambda output: "sub enabled False" in output.splitlines())
          time.sleep((MENU_OPEN + MENU_CLOSE) / 1000 + 0.3)
          menu = bar_state()["popout"]["menu"]
          assert menu["child"]["entries"][1]["enabled"] is False and menu["child"]["opened"] == -1, menu["child"]
          log = shell_log()[start:]
          assert "tray menu not opening entry 1" in log and "tray menu opening Sub" not in log, log[-3000:]
          machine.succeed("pkill -USR2 -f ely-tray-test")
          tray_menu(lambda menu: menu["child"]["entries"][1]["enabled"] is True)
          # Off Sub and back, so the pointer's arrival starts menuOpenDelay again; the wheel takes Sub away during it.
          pointer_to(long, screen)
          start = len(shell_log())
          pointer_to(sub, screen)
          for _ in range(3):
              press("wheel-down")
          below = sub["y"] + sub["height"] / 2
          menu = tray_menu(lambda menu: menu["child"]["entries"][1]["y"] + menu["child"]["entries"][1]["height"] < below)
          time.sleep((MENU_OPEN + MENU_CLOSE) / 1000 + 0.3)
          menu = bar_state()["popout"]["menu"]
          machine.log(f"tray menu after the scroll: {json.dumps(menu)}")
          under = [index for index, entry in enumerate(menu["child"]["entries"]) if entry["y"] <= below < entry["y"] + entry["height"]]
          assert menu["child"]["opened"] == -1 and menu["child"]["selected"] in under, (under, menu["child"]["selected"], menu["child"]["opened"])
          assert "tray menu opening Sub" not in shell_log()[start:]
          # ← leaves the child menu closed under the still pointer; → opens it again at its top, not at the last scroll, with its first entry marked and shown.
          pointer_at(centre(wide), screen)
          start = len(shell_log())
          machine.send_key("left")
          tray_menu(lambda menu: menu["opened"] == -1 and menu["selected"] == 5)
          time.sleep(MENU_OPEN / 1000 + 0.3)
          assert bar_state()["popout"]["menu"]["opened"] == -1
          assert "tray menu opening Wide" not in shell_log()[start:]
          machine.send_key("right")
          menu = tray_menu(lambda menu: menu["opened"] == 5 and menu["child"] is not None and len(menu["child"]["entries"]) == 30 and menu["child"]["selected"] == 0)
          first = menu["child"]["entries"][0]
          assert menu["card"]["y"] <= first["y"] and first["y"] + first["height"] <= menu["card"]["y"] + menu["card"]["height"], (first, menu["card"])
          machine.send_key("esc")
          tray_menu(lambda menu: menu["opened"] == -1)
          pointer_away()

      with subtest("A second level opens beside the first; its entry runs in the program and closes the popout (T27b)"):
          pointer_away()
          menu = tray_menu_shown(screen)
          pointer_to(menu["entries"][0], screen)
          menu = tray_menu(lambda menu: menu["opened"] == 0 and menu["child"] is not None and len(menu["child"]["entries"]) == 4)
          deep = menu["child"]["entries"][3]
          assert deep["text"] == "Alpha deep" and deep["children"] is True, deep
          pointer_to(deep, screen)
          # Beside the first child menu, its first entry level with Alpha deep, once the card takes its place.
          menu = tray_menu(lambda menu: menu["child"] is not None and menu["child"]["opened"] == 3 and menu["child"]["child"] is not None and len(menu["child"]["child"]["entries"]) == 2 and abs(menu["child"]["card"]["x"] - (menu["card"]["x"] + menu["card"]["width"])) < 0.5 and abs(menu["child"]["child"]["entries"][0]["y"] - deep["y"]) < 0.5)
          inner, outer = menu["child"]["card"], menu["card"]
          time.sleep(0.5)
          machine.screenshot(os.path.join(machine.out_dir, "bar-tray-menu.png"))
          picture = screenshot("tray-menu")
          for card in [outer, inner]:
              assert near(pixel(picture, card["x"] + CARD_PAD / 2, card["y"] + card["height"] / 2), BG), card
          pointer_to(menu["child"]["child"]["entries"][0], screen)
          press("left")
          wait_bar(popout_closed)
          wait_for_output(machine, "cat /tmp/ely-tray-test.out", lambda output: "Deep one" in output.splitlines())
          machine.succeed("pkill -f ely-tray-test")
          wait_bar(lambda state: state["tray"] == [])

      with subtest("The session icon is color.danger (B12)"):
          session = bar_state()["rects"]["session"]
          picture = screenshot("session")
          box = tuple(round(v) for v in (session["x"], session["y"], session["x"] + session["width"], session["y"] + session["height"]))
          assert any(near(p, DANGER) for p in picture.crop(box).getdata()), box

      with subtest("Turning DND on adds its icon to the status area"):
          wait_bar(lambda state: state["status"]["dnd"] is False)
          ipc_void("notifications", "toggleDnd")
          wait_bar(lambda state: state["status"]["dnd"] is True)

      with subtest("A click on the DND popout's switch turns DND off; the popout leaves with the icon"):
          state = bar_state()
          pointer_to(state["rects"]["dnd"])
          state = wait_bar(lambda state: state["popout"]["shown"] is True and state["popout"]["item"] == "dnd")
          assert state["popout"]["text"] == STRINGS["bar.dnd.tooltip"], state["popout"]
          click(state["popout"]["toggle"])
          wait_bar(lambda state: state["status"]["dnd"] is False and popout_closed(state))
          ipc_void("notifications", "toggleDnd")
          wait_bar(lambda state: state["status"]["dnd"] is True)
          pointer_away()

      with subtest("An IPC argument keeps its spaces, quotes, $ and leading dash"):
          # Strings.text names an unknown key in its error, so the shell's log shows the key exactly as it arrived.
          key = "-k  'q' \"$HOME\" $(id -u) end"
          machine.log(machine.succeed(ipc_command("background", "text", key)))
          wait_for_output(machine, user_shell(qs_line("log", "--no-color")), lambda log: f'Strings: no zh_CN text for key "{key}"' in log)

      with subtest("A window title is plain text, not markup"):
          markup = "ely<br>bar"
          machine.send_key("meta_l-5")
          wait_bar(lambda state: active_workspace(state) == 5)
          dispatch(f"""hl.dsp.exec_cmd("{FOOT} --title='{markup}' {SLEEP} infinity")""")
          wait_bar(lambda state: state["title"] == markup and state["titleLines"] == 1)

      with subtest("With six occupied workspaces the capsule shows the page of five that holds the active one, and a long title still ends above the tray (B5, B7)"):
          dispatch(f'hl.dsp.exec_cmd("{NM_APPLET} --indicator")')
          wait_bar(lambda state: len(state["tray"]) == 1)
          for workspace in [2, 3, 4, 6]:
              machine.send_key(f"meta_l-{workspace}")
              wait_bar(lambda state: active_workspace(state) == workspace)
              title = "W" * 200 if workspace == 6 else f"{TITLE}-{workspace}"
              dispatch(f'hl.dsp.exec_cmd("{FOOT} --title={title} {SLEEP} infinity")')
              wait_bar(lambda state: state["title"] == title)
          state = wait_bar(lambda state: [(slot["id"], slot["kind"]) for slot in state["workspaces"]["slots"]] == [(6, "active"), (7, "empty"), (8, "empty"), (9, "empty"), (10, "empty")] and capsule_settled(state))
          assert state["titleLines"] == 1, state
          machine.send_key("meta_l-5")
          wait_bar(lambda state: [(slot["id"], slot["kind"]) for slot in state["workspaces"]["slots"]] == [(1, "occupied"), (2, "occupied"), (3, "occupied"), (4, "occupied"), (5, "active")] and capsule_settled(state))
          machine.send_key("meta_l-6")
          state = wait_bar(lambda state: active_workspace(state) == 6 and capsule_settled(state) and state["title"] == "W" * 200)
          title, tray = state["rects"]["title"], state["rects"]["tray"]
          assert tray["height"] > 0 and title["y"] + title["height"] <= tray["y"] - TOKENS["space"]["lg"], (title, tray)

      with subtest("Screenshot of the frame and sidebar with six workspaces, a long title, DND on and the wallpaper paused"):
          ipc_void("background", "toggle")
          pointer_to({"x": monitor()["width"] - 1, "y": monitor()["height"] - 1, "width": 0, "height": 0})
          wait_bar(lambda state: state["title"] == "W" * 200 and popout_closed(state))
          machine.screenshot(os.path.join(machine.out_dir, "bar.png"))

      with subtest("Slots with more app icons than the sidebar holds list fewer, the same number in each; the wheel steps to the next workspace"):
          for workspace in [7, 8, 9, 10]:
              machine.send_key(f"meta_l-{workspace % 10}")
              wait_bar(lambda state: active_workspace(state) == workspace)
              for n in range(3):
                  dispatch(f'hl.dsp.exec_cmd("{FOOT} --app-id=ely-test-{workspace}-{n} {SLEEP} infinity")')
              # A window maps on the workspace active at that moment, so all three map before the next switch.
              wait_json("hyprctl -i 0 -j clients", lambda clients: sum(client["workspace"]["id"] == workspace for client in clients) == 3)
          machine.send_key("meta_l-6")
          wait_bar(lambda state: active_workspace(state) == 6)
          for n in range(2):
              dispatch(f'hl.dsp.exec_cmd("{FOOT} --app-id=ely-test-6-{n} {SLEEP} infinity")')
          wait_json("hyprctl -i 0 -j clients", lambda clients: sum(client["workspace"]["id"] == 6 for client in clients) == 3)
          state = wait_bar(lambda state: [slot["id"] for slot in state["workspaces"]["slots"]] == [6, 7, 8, 9, 10] and all(slot["kind"] != "empty" for slot in state["workspaces"]["slots"]) and capsule_settled(state))
          counts = {len(slot["apps"]) for slot in state["workspaces"]["slots"]}
          workspaces, tray = state["rects"]["workspaces"], state["rects"]["tray"]
          machine.log(f"app icons per slot: {counts}, capsule {workspaces}, tray {tray}")
          assert len(counts) == 1 and counts.pop() < 3, state["workspaces"]
          assert workspaces["y"] + workspaces["height"] <= tray["y"] - 2 * TOKENS["space"]["lg"], (workspaces, tray)
          slot, capsule = state["workspaces"]["slots"][0], state["workspaces"]["capsule"]
          assert (capsule["y"], capsule["height"]) == (slot["y"], slot["height"]), state["workspaces"]
          pointer_to(state["rects"]["workspaces"])
          press("wheel-down")
          wait_bar(lambda state: active_workspace(state) == 7 and capsule_settled(state))
          assert "Workspaces.qml" not in shell_log(), "the workspace capsule logged a warning"
    '';
  }
else
  null
