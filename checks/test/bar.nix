# Boots ely.desktop, with one AI provider whose name and model are long, and checks the frame and top bar (docs/design.md sections 2.8 and 7): their layers, exclusive zones and pixels, the items' order and alignment, the bar's show and hide motion and the popout's opening (1.8 rule 6), the AI entry, workspace slots from real keys, clicks and the wheel with the capsule's switch, the window title, the tray, the clock, volume, network, battery and DND, the popouts, the tray menu's child menus, real mouse clicks on its entries, and the narrowest screen's fold.
{
  pkgs,
  lib,
  self,
}:
let
  desktop = import ./lib/desktop.nix {
    inherit pkgs self;
    user = "alice";
  };
  trayTest = import ./lib/tray-test.nix { inherit pkgs; };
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
      ely = {
        kernel.enable = true;
        # Its name and model are longer than the AI entry's popout has room for; nothing sends it a request.
        ai = {
          enable = true;
          owner = "alice";
          models = import ./lib/models.nix { inherit pkgs; };
          providers.${lib.strings.replicate 60 "p"} = {
            kind = "local";
            endpoint = "http://127.0.0.1:9/v1";
            model = lib.strings.replicate 60 "m";
          };
        };
      };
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

      ${desktop.pythonHelpers}
      ${desktop.ipcHelpers}
      ${desktop.pointerHelpers}
      ${desktop.imageHelpers}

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
      BAR_HEIGHT = BAR["height"]
      RADIUS = TOKENS["radius"]["frame"]
      MOTION = TOKENS["motion"]
      GAP = TOKENS["space"]["lg"]
      RECORDING = "/tmp/ely-bar.nut"
      # The column the bar's edge is read on, in the empty space between the window title and the tray, and how much of it is recorded.
      EDGE_COLUMN, EDGE_SPAN = 800, 64
      # How much of a column the popout's bottom edge is read on: from the bar's last row to above the 800 px screen's bottom frame, an even height for wf-recorder, deep enough for the control center's view.
      POPOUT_SPAN = 800 - BAR_HEIGHT - FRAME
      TITLE = "ely-bar-test"
      # A workspace slot with n apps is this wide (docs/design.md section 7).
      SLOT = BAR["workspaceSlot"]
      APP_STEP = TOKENS["size"]["icon"]["sm"] + TOKENS["space"]["xs"]
      PAD = (BAR_HEIGHT - 2 * TOKENS["space"]["xs"] - BAR["workspaceActive"]) / 2
      MODES = {STRINGS[f"common.ai.mode.{mode}"]: "cloud" if mode == "cloud" else "memory" for mode in ["local", "cloud", "none"]}

      ${builtins.readFile ./lib/bar-state.py}

      ${builtins.readFile ./lib/bar-layout.py}

      ${builtins.readFile ./lib/recording.py}

      ${builtins.readFile ./lib/bar-motion.py}

      ${builtins.readFile ./lib/bar-pointer.py}

      ${builtins.readFile ./lib/bar-tray-close.py}

      def volume_set(*args):
          machine.succeed(user_shell(" ".join([WPCTL, *args])))

      start_all()
      wait_for_shell(machine)

      with subtest("The ely-bar layers reserve the bar at the top and the frame on the other edges; the items sit in order on the bar's middle line (B1)"):
          layers = wait_json("hyprctl -i 0 -j layers", lambda layers: sum(layer["namespace"] == "ely-bar" for screen in layers.values() for level in screen["levels"].values() for layer in level) == 8)
          machine.log(json.dumps(layers))
          machine.log(json.dumps(monitor()))
          assert monitor()["scale"] == 1, monitor()
          wait_reserved(BAR_HEIGHT)
          state = wait_bar(lambda state: state["edge"] == BAR_HEIGHT)
          assert state["input"] == {"x": 0, "y": 0, "width": monitor()["width"], "height": BAR_HEIGHT}, state["input"]
          check_bar(state)

      with subtest("The frame is opaque color.bg with a rounded inner edge and a shadow on the desktop; inside it the paused wallpaper shows (B1, B2, B3, W2)"):
          ipc_void("background", "toggle")
          wait_ipc(lambda paused: paused != "", "background", "pausedScreens")
          pointer_to({"x": 640, "y": 400, "width": 0, "height": 0})
          wait_json("hyprctl -i 0 -j cursorpos", lambda at: (at["x"], at["y"]) == (640, 400))
          shown = wait_for_drawn(None, (0, 0, monitor()["width"], monitor()["height"]))
          ipc_void("bar", "toggle")
          wait_reserved(FRAME)
          # The hidden bar leaves only the frame, which takes no input.
          assert wait_bar(lambda state: state["edge"] == FRAME)["input"]["width"] == 0
          hidden = screenshot("hidden")
          ipc_void("bar", "toggle")
          wait_bar(lambda state: state["edge"] == BAR_HEIGHT)
          ipc_void("background", "toggle")
          points = {name: (pixel(shown, x, y), pixel(hidden, x, y)) for name, (x, y) in {"bar": (EDGE_COLUMN, 20), "left": (5, 400), "right": (1275, 400), "bottom": (640, 795), "corner": (15, BAR_HEIGHT + 5), "arc": (FRAME + RADIUS, BAR_HEIGHT + RADIUS), "shade": (EDGE_COLUMN, BAR_HEIGHT + 2), "clear": (EDGE_COLUMN, BAR_HEIGHT + 20), "middle": (600, 400)}.items()}
          machine.log(f"frame pixels (shown, hidden): {points}")
          for name in ["bar", "left", "right", "bottom", "corner"]:
              assert points[name][0] == BG, (name, points[name])
          for name in ["left", "right", "bottom"]:
              assert points[name][1] == BG, (name, points[name])
          assert points["arc"][0] == points["arc"][1], points["arc"]
          assert darker(points["shade"][0], points["middle"][0]) and darker(points["shade"][0], points["shade"][1]), points
          assert points["clear"][0] == points["clear"][1], points
          # W2: inside the frame and clear of the shadow and the corners, the shown bar changes no wallpaper pixel.
          inside = (FRAME + RADIUS, BAR_HEIGHT + RADIUS, monitor()["width"] - FRAME - RADIUS, monitor()["height"] - FRAME - RADIUS)
          assert shown.crop(inside).tobytes() == hidden.crop(inside).tobytes(), inside

      with subtest("bar toggle grows the bar from the top with drawerIn and shrinks it with drawerOut and the rebound (B13)"):
          # The VM's display offers 1280x800 only at 75 Hz, faster than its software rendering draws a frame, so motion is measured at 60 Hz.
          lua = 'hl.monitor({ output = "%s", mode = "1280x800@60", position = "0x0", scale = "1" })' % monitor()["name"]
          machine.log(machine.succeed(user_shell(f"hyprctl -i 0 eval {shlex.quote(lua)}")))
          wait_json("hyprctl -i 0 -j monitors", lambda monitors: [round(m["refreshRate"]) for m in monitors] == [60])
          ipc_void("background", "toggle")
          opening, closing = [], []
          # D25: rule 6 judges BarWindow's own frame logs in batches of 5 until 5 usable per direction (at most 30); one screen recording per direction cross-checks the drawn pixels (design.md 1.8).
          results, excluded = {}, {"open": 0, "close": 0}
          while True:
              for _ in range(5):
                  closing.append(bar_toggle_motion("close"))
                  wait_bar(lambda state: state["edge"] == FRAME)
                  opening.append(bar_toggle_motion("open"))
                  wait_bar(lambda state: state["edge"] == BAR_HEIGHT)
              for name, logs, token, rebound, ranges, ends in [("open", opening, "drawerIn", False, "OPEN", (FRAME, BAR_HEIGHT)), ("close", closing, "drawerOut", True, "CLOSE", (BAR_HEIGHT, FRAME))]:
                  for frames in logs:
                      assert (frames[0][1], frames[-1][1]) == ends, (name, frames)
                  if name in results:
                      continue
                  verdict, total = judge_bar(logs, token, rebound, ranges, BAR_HEIGHT - FRAME)
                  machine.log(f"bar toggle {name}: batch {len(logs) // 5} excluded {total - excluded[name]} of 5")
                  excluded[name] = total
                  if verdict is not None:
                      machine.log(f"bar toggle {name}: {verdict}")
                      assert verdict["failures"] == [], (name, verdict)
                      results[name] = verdict
              if len(results) == 2 or len(opening) >= 30:
                  break
          assert len(results) == 2, f"fewer than 5 usable logs in {len(opening)}: {results}"
          bar_drawn_as_logged("close")
          wait_bar(lambda state: state["edge"] == FRAME)
          bar_drawn_as_logged("open")
          wait_bar(lambda state: state["edge"] == BAR_HEIGHT)
          ipc_void("background", "toggle")

      with subtest("The AI entry shows the mark, the mode's icon and the mode's name in a row (B4)"):
          state = wait_bar(lambda state: state["edge"] == BAR_HEIGHT)
          assert state["ai"]["label"] in MODES and state["ai"]["glyph"] == MODES[state["ai"]["label"]], state["ai"]

      with subtest("Without windows the title is bar.window.empty, five empty slots follow the active first one, and no battery item shows (B5)"):
          state = wait_bar(lambda state: state["title"] == STRINGS["bar.window.empty"] and active_workspace(state) == 1 and capsule_settled(state))
          assert [(slot["id"], slot["kind"], slot["apps"], slot["width"]) for slot in state["workspaces"]["slots"]] == [(1, "active", [], SLOT)] + [(n, "empty", [], SLOT) for n in range(2, 6)], state["workspaces"]
          assert state["workspaces"]["slots"][0]["x"] == PAD, state["workspaces"]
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
          assert state["workspaces"]["slots"][0]["width"] == SLOT + APP_STEP, state["workspaces"]
          check_bar(state)
          machine.send_key("meta_l-2")
          state = wait_bar(lambda state: state["title"] == STRINGS["bar.window.empty"] and active_workspace(state) == 2 and capsule_settled(state))
          assert state["workspaces"]["slots"][0]["kind"] == "occupied", state["workspaces"]

      with subtest("The wheel over the workspaces moves to the neighbouring workspace"):
          pointer_to(state["rects"]["workspaces"])
          press("wheel-up")
          wait_bar(lambda state: active_workspace(state) == 1 and state["title"] == TITLE and capsule_settled(state))

      with subtest("Clicking an empty slot switches to it; the capsule's leading edge leaves first and it lengthens on the way (B5, B6)"):
          # Empty workspace 2 to empty slot 4: both slots are SLOT wide, so any extra length is the stretch (design.md 7, B6).
          machine.send_key("meta_l-2")
          wait_bar(lambda state: active_workspace(state) == 2 and capsule_settled(state))
          state = pointer_away()
          workspaces = state["rects"]["workspaces"]
          slot = state["workspaces"]["slots"][3]
          assert [state["workspaces"]["slots"][i]["width"] for i in (1, 3)] == [SLOT, SLOT], state["workspaces"]
          # A row inside the capsule's top side, clear of the marks in the middle.
          y = workspaces["y"] + PAD + 2
          width = workspaces["width"] + workspaces["width"] % 2
          recording = record(f"{round(workspaces['x'])},{round(y)} {round(width)}x2", lambda: click({"x": workspaces["x"] + slot["x"], "y": workspaces["y"], "width": slot["width"], "height": workspaces["height"]}), 1.5)
          lengths = [sum(near(p, FOCUS) for p in row) for row in recording["pixels"]]
          machine.log(f"capsule lengths: {lengths}")
          state = wait_bar(lambda state: active_workspace(state) == 4 and capsule_settled(state))
          # The token motion peaks 16 px over SLOT on this two-slot move; a quarter slot leaves room for dropped frames.
          assert lengths[0] == lengths[-1] and max(lengths) > lengths[0] + SLOT / 4, lengths
          machine.send_key("meta_l-1")
          wait_bar(lambda state: active_workspace(state) == 1 and capsule_settled(state))

      with subtest("The clock shows the VM's hour and minute on one line (B9)"):
          assert STRINGS["common.format.time"] == "HH:mm"
          date = "date '+%H:%M'"

          def clock_matches(output):
              before, state, after = output.split("\n")[:3]
              return before == after and screen_state(state)["clock"] == before

          output = wait_for_output(machine, user_shell(f"{date}; {ipc_line('bar', 'state')}; {date}"), clock_matches)
          machine.log(output)

      with subtest("Volume and mute changes reach the status area"):
          machine.wait_until_succeeds(user_shell(f"{WPCTL} inspect @DEFAULT_AUDIO_SINK@"), timeout=60)
          volume_set("set-mute", "@DEFAULT_AUDIO_SINK@", "0")
          for value, percent, glyph in [("0.3", 30, "volume_down"), ("0.8", 80, "volume_up"), ("0", 0, "volume_mute")]:
              volume_set("set-volume", "@DEFAULT_AUDIO_SINK@", value)
              wait_bar(lambda state: state["status"]["volume"] == {"ready": True, "percent": percent, "muted": False, "glyph": glyph})
          volume_set("set-volume", "@DEFAULT_AUDIO_SINK@", "0.5")
          volume_set("set-mute", "@DEFAULT_AUDIO_SINK@", "1")
          wait_bar(lambda state: state["status"]["volume"] == {"ready": True, "percent": 50, "muted": True, "glyph": "volume_off"})
          volume_set("set-mute", "@DEFAULT_AUDIO_SINK@", "0")
          state = wait_bar(lambda state: state["status"]["volume"]["glyph"] == "volume_down")

      with subtest("The wheel over the volume icon steps the volume by 5%"):
          pointer_away()
          pointer_to(state["rects"]["volume"])
          press("wheel-up")
          wait_bar(lambda state: state["status"]["volume"]["percent"] == 55)
          output = machine.succeed(user_shell(f"{WPCTL} get-volume @DEFAULT_AUDIO_SINK@"))
          assert output == "Volume: 0.55\n", repr(output)

      with subtest("Disconnecting the network shows it as not connected, reconnecting as wired"):
          wired = {"kind": "wired", "glyph": "lan"}
          wait_bar(lambda state: state["status"]["network"] == wired)
          machine.succeed(f"{NMCLI} device disconnect eth1")
          wait_bar(lambda state: state["status"]["network"] == {"kind": "none", "glyph": "wifi_off"})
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

      with subtest("Hovering any bar item for tooltipDelay and 500 ms more opens nothing (D26)"):
          state = wait_bar(lambda state: active_workspace(state) == 1 and state["title"] == TITLE)
          for name, rect in [(name, state["rects"][name]) for name in ["ai", "workspaces", "title", "weather", "network", "volume", "clock", "session"]] + [("tray", state["tray"][0])]:
              pointer_to(rect)
              elapse((MOTION["duration"]["tooltipDelay"] + 500) / 1000)
              popout = bar_state()["popout"]
              assert (popout["shown"], popout["engaged"], popout["item"]) == (False, False, ""), (name, popout)
          assert "ely-bar-popout" not in layer_namespaces(), layer_namespaces()
          pointer_away()

      with subtest("A click on the title opens the window popout with the title and a live preview on its own surface; a right click on the tray moves it there without closing (B11)"):
          closed = screenshot("closed")
          click(state["rects"]["title"])
          state = wait_bar(lambda state: state["popout"]["shown"] is True and state["popout"]["item"] == "window" and state["popout"]["preview"]["live"] is True and state["popout"]["rect"]["width"] == BAR["popoutPreview"] + 2 * TOKENS["space"]["lg"])
          assert state["popout"]["text"] == json.loads(machine.succeed(user_shell("hyprctl -i 0 -j activewindow")))["title"], state["popout"]
          title, rect = state["rects"]["title"], state["popout"]["rect"]
          # Under the title's centre, or kept clear of the frame's left corner.
          assert rect["y"] == BAR_HEIGHT and (abs(rect["x"] + rect["width"] / 2 - (title["x"] + title["width"] / 2)) <= 1 or rect["x"] == FRAME + 2 * RADIUS), state["popout"]
          assert "ely-bar-popout" in layer_namespaces(), layer_namespaces()
          preview = state["popout"]["preview"]
          box = tuple(round(v) for v in (preview["x"], preview["y"], preview["x"] + preview["width"], preview["y"] + preview["height"]))
          colors = wait_for_drawn(closed, (preview["x"], preview["y"], preview["width"], preview["height"])).crop(box).getcolors(maxcolors=1 << 20)
          machine.log(f"preview {box}: {len(colors)} colours {colors[:4]}")
          assert len(colors) > 1, box
          pointer_to(state["tray"][0])
          press("right")
          seen = []
          while not seen or seen[-1][1] != "tray":
              popout = bar_state()["popout"]
              seen.append((popout["shown"], popout["item"]))
              assert len(seen) < 200, seen
          machine.log(f"popout while moving: {seen}")
          assert all(shown for shown, _ in seen), seen
          # Settled on the tray item, the popout does not resize again.
          wait_bar(lambda state: state["popout"]["item"] == "tray" and state["popout"]["resting"])
          resizes = shell_log().count("bar: popout resizing")
          elapse(1)
          assert shell_log().count("bar: popout resizing") == resizes, resizes
          pointer_away()

      with subtest("Closing the previewed window with its popout open closes the popout: the open popout holds the keys, so Hyprland focuses no other window; the shell keeps its Wayland connection (T27g, D26)"):
          dispatch(f'hl.dsp.exec_cmd("{FOOT} --title=ely-bar-closing {SLEEP} infinity")')
          closing = wait_json("hyprctl -i 0 -j activewindow", lambda window: window.get("title") == "ely-bar-closing")
          state = wait_bar(lambda state: state["title"] == "ely-bar-closing")
          click(state["rects"]["title"])
          wait_bar(lambda state: state["popout"]["shown"] is True and state["popout"]["item"] == "window" and state["popout"]["preview"]["live"] is True)
          machine.succeed(f"kill {closing['pid']}")
          wait_bar(lambda state: state["title"] == STRINGS["bar.window.empty"] and popout_closed(state))
          machine.log(machine.succeed(user_shell("hyprctl -i 0 activewindow")))
          assert "has no window, closing" in shell_log()
          # Released, the keys go back: the pointer on the window under it focuses it.
          pointer_away()
          wait_bar(lambda state: state["title"] == TITLE)
          assert_shell_kept(machine)

      with subtest("The popout opens, moves and closes on the spring by its frame log, and the screen shows the logged edges (B11, design.md 1.8 liquid motion)"):
          # On an empty workspace: foot's background (#242424) is within near() of color.bg and would hide the edge.
          machine.send_key("meta_l-2")
          wait_bar(lambda state: active_workspace(state) == 2 and capsule_settled(state))
          ipc_void("background", "toggle")
          before = [item["id"] for item in bar_state()["tray"]]
          dispatch(f'hl.dsp.exec_cmd("{TRAY_TEST} plain")')
          state = wait_bar(lambda state: len(state["tray"]) == len(before) + 1 and capsule_settled(state))
          rects, bounds, plain = state["rects"], popout_bounds(), next(item for item in state["tray"] if item["id"] not in before)
          click(rects["weather"])
          wait_bar(lambda state: state["popout"]["item"] == "weather" and [line["text"] for line in state["popout"]["lines"]] == [STRINGS["weather.unset"]])
          pointer_away()
          bare = screenshot("popout-desktop")

          def right_click(rect):
              pointer_to(rect)
              press("right")

          # D25: batches of 5 until rule 6 has 5 usable logs of each, at most 30; an action's first verdict is final. The menu-less program's one line to the weather item's keeps the height, so a side is judged; the weather item's to the control center's view changes it.
          logs: dict[str, list] = {"open": [], "side": [], "move": [], "close": []}
          judges = {"open": ("popout open", False), "side": ("popout move between items of one height", False), "move": ("popout move", False), "close": ("popout close", True)}
          picked, excluded = {}, dict.fromkeys(logs, 0)
          while True:
              for _ in range(5):
                  logs["open"].append(popout_motion(lambda: right_click(plain), "open"))
                  logs["side"].append(popout_motion(lambda: click(rects["weather"]), "move"))
                  logs["move"].append(popout_motion(lambda: click(rects["status"]), "move"))
                  logs["close"].append(popout_motion(lambda: click(rects["status"]), "close"))
                  wait_bar(popout_closed)
              for key, (name, closing) in judges.items():
                  if key in picked:
                      continue
                  verdict, total = judge_spring(name, logs[key], closing, bounds)
                  machine.log(f"{name}: batch {len(logs[key]) // 5} excluded {total - excluded[key]} of 5")
                  excluded[key] = total
                  if verdict is not None:
                      assert verdict["failures"] == [], (name, verdict)
                      picked[key] = verdict["edge"]
              if len(picked) == 4 or len(logs["open"]) >= 30:
                  break
          assert len(picked) == 4, f"fewer than 5 usable logs in {len(logs['open'])}: {picked}"
          side = picked["side"]
          assert (picked["open"], picked["move"], picked["close"]) == (1, 1, 1) and side in [2, 3], picked
          # An opening a click on another item interrupts while it runs: the move starts from the edges the opening last drew (design.md 1.8, retargeting). It starts 50–90 ms after the click and runs 630–820 ms on this host, so 300 ms after the click falls inside it; polling the log is too slow.
          cursor, weather = log_cursor(), pointer_events(rects["weather"])
          right_click(plain)
          elapse(0.3)
          send_events(weather)
          press("left")
          log = wait_for_output(machine, log_since_cmd(cursor), lambda log: "popout move motion ended" in log, whole=True)
          motions, starts = popout_motions(log), popout_starts(log)
          assert [motion[:2] for motion in motions] == [("open", "interrupted"), ("move", "ended")] and [kind for kind, _ in starts] == ["open", "move"], (motions, starts)
          drawn = motions[0][2][-1]
          assert {name: starts[1][1][name] for name in ["reach", "left", "right"]} == {"reach": drawn[1], "left": drawn[2], "right": drawn[3]}, (drawn, starts[1])
          pointer_away()
          # Columns of the menu-less program's popout, of where the weather popout overlaps the control center's and of the control center's, and a row through the middle of the lower of the two one-line popouts, clear of the drawer's corners.
          shown, beside, grown = logs["open"][0][-1], logs["side"][0][-1], logs["move"][0][-1]
          low = min(frame[1] for frame in logs["side"][0])
          drawn_as_logged(1, (shown[2] + shown[3]) // 2, lambda: right_click(plain), 1.2, "open", bounds, bare)
          drawn_as_logged(side, BAR_HEIGHT + low // 2, lambda: click(rects["weather"]), 1.2, "move", bounds, bare)
          drawn_as_logged(1, (max(beside[2], grown[2]) + min(beside[3], grown[3])) // 2, lambda: click(rects["status"]), 1.5, "move", bounds, bare)
          drawn_as_logged(1, (grown[2] + grown[3]) // 2, lambda: click(rects["status"]), 1.5, "close", bounds, bare)
          wait_bar(popout_closed)
          machine.succeed("pkill -f 'ely-tray-test.py plain'")
          wait_bar(lambda state: len(state["tray"]) == len(before))
          ipc_void("background", "toggle")
          machine.send_key("meta_l-1")
          wait_bar(lambda state: active_workspace(state) == 1 and capsule_settled(state))

      with subtest("Moving from the weather item to the control center's view, the popout's right edge stops at the frame's corner where its overshoot would pass it (D22)"):
          bound = monitor()["width"] - FRAME - 2 * RADIUS
          state = bar_state()
          click(state["rects"]["weather"])
          wait_bar(lambda state: state["popout"]["shown"] is True and state["popout"]["item"] == "weather" and state["popout"]["resting"])
          start = bar_state()["popout"]["rect"]
          frames = popout_motion(lambda: click(state["rects"]["status"]), "move")
          machine.log(f"popout from {start} to the control center, bound {bound}: {frames}")
          assert frames[-1][3] == bound, frames
          # Unbounded, the spring's first overshoot of 8.35 % of the travel would carry the right edge 2 px or more past the bound.
          assert bound - (start["x"] + start["width"]) > 24, (start, bound)
          assert all(right <= bound and left >= FRAME + 2 * RADIUS for _, _, left, right in frames), frames
          click(state["rects"]["status"])
          wait_ipc(lambda open: open == "false", "bar", "controlCenterOpen")
          pointer_away()

      with subtest("A click pins the popout: hovering another item or leaving keeps it; Esc, a click outside or on its item closes it; a click on another item moves it there, still pinned (D22 (8), D26, design.md 2.8)"):
          state = bar_state()
          rects, away = state["rects"], {"x": 640, "y": 400, "width": 0, "height": 0}

          def pinned(item):
              return wait_bar(lambda state: state["popout"]["shown"] is True and state["popout"]["item"] == item)

          click(rects["title"])
          pinned("window")
          for rect in [rects["volume"], away]:
              pointer_to(rect)
              elapse((MOTION["duration"]["tooltipDelay"] + MOTION["duration"]["fast"]) / 1000 + 1)
              popout = bar_state()["popout"]
              assert (popout["shown"], popout["item"]) == (True, "window"), popout
          machine.send_key("esc")
          wait_bar(popout_closed)
          click(rects["title"])
          pinned("window")
          click(rects["title"])
          wait_bar(popout_closed)
          click(rects["title"])
          pinned("window")
          click(away)
          wait_bar(popout_closed)
          click(rects["title"])
          pinned("window")
          pointer_to(state["tray"][0])
          press("right")
          pinned("tray")
          machine.send_key("esc")
          pointer_away()
          assert "outside the pinned popout, closing it" in shell_log()

      with subtest("With two screens one popout is pinned at a time: pinned by a click on the title (on the screen with a window) or a right click on a tray icon on either screen, it closes on a click outside or Esc with the pointer on either screen, or when the other screen pins; hovering the other screen opens nothing; its screen's removal unpins it (D22 (8), design.md 2.8)"):
          cursor = machine.succeed("journalctl --no-pager -n 1 -o cat --show-cursor").splitlines()[-1].removeprefix("-- cursor: ")
          machine.succeed(user_shell("hyprctl -i 0 output create headless ELY-2"))
          lua = 'hl.monitor({ output = "ELY-2", mode = "1280x800@60", position = "1280x0", scale = "1" })'
          machine.log(machine.succeed(user_shell(f"hyprctl -i 0 eval {shlex.quote(lua)}")))
          monitors = wait_json("hyprctl -i 0 -j monitors", lambda monitors: [(m["x"], m["width"], m["scale"]) for m in monitors if m["name"] == "ELY-2"] == [(1280, 1280, 1)])
          first = next(m["name"] for m in monitors if m["name"] != "ELY-2")
          places, other = {m["name"]: m for m in monitors}, {first: "ELY-2", "ELY-2": first}

          def screens(predicate=lambda states: True):
              def read(output):
                  return {state["screen"]: state for state in json.loads(output)}
              return read(wait_ipc(lambda output: set(read(output)) == {first, "ELY-2"} and predicate(read(output)), "bar", "state"))

          def pinned_on(name, item):
              return lambda states: (states[name]["popout"]["shown"], states[name]["popout"]["item"]) == (True, item) and not states[other[name]]["popout"]["shown"]

          def none_pinned(states):
              return all(not state["popout"]["shown"] for state in states.values())

          def pointer_on(name, rect=None):
              pointer_to(rect or {"x": 640, "y": 400, "width": 0, "height": 0}, places[name], monitors)

          states = screens(lambda states: len(states["ELY-2"]["tray"]) > 0)
          # 2.6 item 5 per screen: the first screen's wallpaper appeared long ago, so a bar released by any screen would show on ELY-2 before ELY-2's own wallpaper.
          order = wait_for_output(machine, f"journalctl --no-pager -o cat -t ely-shell --after-cursor={shlex.quote(cursor)} | grep -E 'wallpaper on ELY-2 has appeared|bar: bar on ELY-2 showing'", lambda output: "showing" in output).splitlines()
          assert "has appeared" in order[0] and "showing" in order[1], order
          entries ={"title": ("window", "left"), "tray": ("tray", "right")}

          def pin(name, entry):
              rect = states[name]["rects"]["title"] if entry == "title" else states[name]["tray"][0]
              pointer_on(name, rect)
              # The press waits until Hyprland has the pointer there: right after a move across screens it pinned nothing (T41a).
              at = (places[name]["x"] + rect["x"] + rect["width"] / 2, places[name]["y"] + rect["y"] + rect["height"] / 2)
              wait_json("hyprctl -i 0 -j cursorpos", lambda pos: abs(pos["x"] - at[0]) <= 2 and abs(pos["y"] - at[1]) <= 2)
              press(entries[entry][1])
              screens(pinned_on(name, entries[entry][0]))

          for entry, name, exit in [(entry, name, exit) for entry, name in [("title", first), ("tray", first), ("tray", "ELY-2")] for exit in ["click", "click there", "esc", "esc there", "pin there"]]:
              machine.log(f"pinned by the {entry} on {name}, then {exit}")
              pin(name, entry)
              if exit == "pin there":
                  pin(other[name], "tray")
                  machine.send_key("esc")
              else:
                  pointer_on(other[name] if exit.endswith("there") else name)
                  press("left") if exit.startswith("click") else machine.send_key("esc")
              screens(none_pinned)
          log = shell_log()
          assert all(f"a click on {name} outside the pinned popout, closing it" in log for name in [first, "ELY-2"]) and "a popout on another screen is pinned, closing this one" in log
          pin(first, "tray")
          pointer_on("ELY-2", states["ELY-2"]["rects"]["volume"])
          elapse((MOTION["duration"]["tooltipDelay"] + MOTION["duration"]["fast"]) / 1000 + 1)
          assert pinned_on(first, "tray")(screens()), screens()
          machine.send_key("esc")
          pin("ELY-2", "tray")
          machine.succeed(user_shell("hyprctl -i 0 output remove ELY-2"))
          wait_json("hyprctl -i 0 -j monitors", lambda monitors: [m["name"] for m in monitors] == [first])
          wait_ipc(lambda output: len(json.loads(output)) == 1, "bar", "state")
          click(bar_state()["rects"]["weather"])
          wait_bar(lambda state: (state["popout"]["shown"], state["popout"]["item"]) == (True, "weather"))
          pointer_away()

      with subtest("A tray program's exit removes its icon and its place (B8)"):
          machine.succeed("pkill -f nm-applet")
          state = wait_bar(lambda state: state["tray"] == [])
          assert state["rects"]["tray"]["width"] == 0, state["rects"]["tray"]
          assert "Tray.qml" not in shell_log(), "the tray logged a warning on the program's exit"

      MENU_OPEN, MENU_CLOSE = MOTION["duration"]["menuOpenDelay"], MOTION["duration"]["menuCloseDelay"]
      CARD_PAD = TOKENS["space"]["sm"]

      # A pointer at (x, y), with the screen read once for a path of several moves.
      def point_on(point, screen):
          pointer_to({"x": point[0], "y": point[1], "width": 0, "height": 0}, screen)

      # On a timeout the shell's own log, the compositor's surfaces and the pointer go to the test's log, as the journal on the console drops lines.
      def tray_menu(predicate):
          try:
              return wait_bar(lambda state: state["popout"]["item"] == "tray" and predicate(state["popout"]["menu"]))["popout"]["menu"]
          except Exception:
              machine.log(shell_log()[-20000:])
              machine.log(machine.succeed(user_shell("hyprctl -i 0 -j layers; hyprctl -i 0 -j clients; hyprctl -i 0 cursorpos; cat /tmp/ely-tray-test.out")))
              raise

      # Opened by a right click, the drawer at its full width.
      def tray_menu_shown(screen):
          pointer_to(bar_state()["tray"][0], screen)
          press("right")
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

          # On the drawer's right edge, or its left where the screen ends first, its first entry level with Alpha; the card takes its place once its size is known.
          def placed(state):
              menu, popout = state["popout"]["menu"], state["popout"]["rect"]
              return menu["child"] is not None and (abs(menu["card"]["x"] - (popout["x"] + popout["width"])) < 0.5 or abs(menu["card"]["x"] + menu["card"]["width"] - popout["x"]) < 0.5) and abs(menu["child"]["entries"][0]["y"] - alpha["y"]) < 0.5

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
          elapse(MENU_CLOSE / 1000 + 0.3)
          assert bar_state()["popout"]["menu"]["opened"] == 0, bar_state()["popout"]["menu"]

      with subtest("Across the safe triangle the child menu stays and Beta, passed on the way, does not open; straight down to Beta it does (T27b)"):
          menu = bar_state()["popout"]["menu"]
          card = menu["card"]
          apex = centre(alpha)
          # A point over Beta inside the triangle from Alpha's middle to the child menu's near side.
          right = card["x"] >= alpha["x"] + alpha["width"] - 0.5
          side = card["x"] if right else card["x"] + card["width"]
          y = beta["y"] + beta["height"] / 2
          low = apex[0] + (y - apex[1]) * (side - apex[0]) / (card["y"] + card["height"] - apex[1])
          over = ((low + (min(beta["x"] + beta["width"], side) if right else max(beta["x"], side))) / 2, y)
          assert (low < over[0] < beta["x"] + beta["width"]) if right else (beta["x"] < over[0] < low), (low, over, beta, card)
          for t in [0.25, 0.5, 0.75, 1]:
              point_on((apex[0] + t * (over[0] - apex[0]), apex[1] + t * (over[1] - apex[1])), screen)
              elapse(0.05)
          elapse((MENU_OPEN + MENU_CLOSE) / 1000 + 0.2)
          menu = bar_state()["popout"]["menu"]
          assert menu["opened"] == 0, menu
          target = centre(menu["child"]["entries"][2])
          for t in [0.5, 1]:
              point_on((over[0] + t * (target[0] - over[0]), over[1] + t * (target[1] - over[1])), screen)
              elapse(0.05)
          menu = tray_menu(lambda menu: menu["child"] is not None and menu["child"]["selected"] == 2)
          assert menu["opened"] == 0, menu
          assert "tray menu opening Beta" not in shell_log()
          point_on(apex, screen)
          elapse(0.1)
          pointer_to(beta, screen)
          menu = tray_menu(lambda menu: menu["opened"] == 1)
          machine.log(f"tray menu after Beta: {json.dumps(menu)}")
          assert menu["openedAfter"] >= MENU_OPEN and menu["closedAfter"] >= MENU_CLOSE, menu

      with subtest("Leaving the whole popout closes the open child menu after menuCloseDelay; the popout stays open (T27b, D26)"):
          cursor = log_cursor()
          pointer_to({"x": 640, "y": 400, "width": 0, "height": 0}, screen)
          tray_menu(lambda menu: menu["opened"] == -1)
          log = wait_for_output(machine, log_since_cmd(cursor), lambda log: "tray menu closing Beta" in log, whole=True)
          closing = re.findall(r"tray menu closing Beta ([0-9]+) ms after the pointer left it", log)
          assert closing and int(closing[0]) >= MENU_CLOSE, log[-3000:]
          assert bar_state()["popout"]["shown"] is True and "popout closing" not in log, log[-3000:]
          pointer_away()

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
          assert "asks for its menu" in shell_log()
          pointer_away()

      check_tray_closing(screen)

      with subtest("A menu past its room is capped: the first level at a preview's width, a child menu at the wider side of its parent and the screen's height; it scrolls, a scroll during menuOpenDelay re-reads the entry under the pointer, and a key-opened menu shows its first entry (T27b)"):
          pointer_away()
          menu = tray_menu_shown(screen)
          width, height = screen["width"] / screen["scale"], screen["height"] / screen["scale"]
          rect = bar_state()["popout"]["rect"]
          wide = menu["entries"][5]
          assert wide["width"] == BAR["popoutPreview"] and rect["x"] + rect["width"] <= width, (wide, rect)
          click(wide)
          # Wider and taller than its room: beside the drawer, which stays in sight, as wide as the wider side of it (T27d2).
          side = max(rect["x"], width - rect["x"] - rect["width"])
          menu = tray_menu(lambda menu: menu["opened"] == 5 and menu["child"] is not None and len(menu["child"]["entries"]) == 30 and abs(menu["card"]["width"] - side) < 0.5 and menu["card"]["height"] == height)
          card, long = menu["card"], menu["child"]["entries"][0]
          assert card["y"] == 0 and (card["x"] + card["width"] <= rect["x"] + 0.5 or card["x"] >= rect["x"] + rect["width"] - 0.5), (card, rect)
          assert abs(long["x"] - (card["x"] + CARD_PAD)) < 0.5 and abs(long["x"] + long["width"] - (card["x"] + card["width"] - CARD_PAD)) < 0.5, long
          sub = menu["child"]["entries"][1]
          assert sub["text"] == "Sub" and sub["children"] is True, sub
          # Sub turns off 100 ms after the signal, inside menuOpenDelay from the pointer's arrival: the waiting entry is read again when it is due.
          cursor = log_cursor()
          machine.succeed("pkill -USR2 -f ely-tray-test")
          pointer_to(sub, screen)
          wait_for_output(machine, "cat /tmp/ely-tray-test.out", lambda output: "sub enabled False" in output.splitlines())
          elapse((MENU_OPEN + MENU_CLOSE) / 1000 + 0.3)
          menu = bar_state()["popout"]["menu"]
          assert menu["child"]["entries"][1]["enabled"] is False and menu["child"]["opened"] == -1, menu["child"]
          log = log_since(cursor)
          assert "tray menu not opening entry 1" in log and "tray menu opening Sub" not in log, log[-3000:]
          machine.succeed("pkill -USR2 -f ely-tray-test")
          tray_menu(lambda menu: menu["child"]["entries"][1]["enabled"] is True)
          # Off Sub and back, so the pointer's arrival starts menuOpenDelay again; the wheel takes Sub away during it.
          pointer_to(long, screen)
          cursor = log_cursor()
          pointer_to(sub, screen)
          for _ in range(3):
              press("wheel-down")
          below = sub["y"] + sub["height"] / 2
          menu = tray_menu(lambda menu: menu["child"]["entries"][1]["y"] + menu["child"]["entries"][1]["height"] < below)
          elapse((MENU_OPEN + MENU_CLOSE) / 1000 + 0.3)
          menu = bar_state()["popout"]["menu"]
          machine.log(f"tray menu after the scroll: {json.dumps(menu)}")
          under = [index for index, entry in enumerate(menu["child"]["entries"]) if entry["y"] <= below < entry["y"] + entry["height"]]
          assert menu["child"]["opened"] == -1 and menu["child"]["selected"] in under, (under, menu["child"]["selected"], menu["child"]["opened"])
          assert "tray menu opening Sub" not in log_since(cursor)
          # ← leaves the child menu closed under the still pointer; → opens it again at its top, not at the last scroll, with its first entry marked and shown.
          point_on(centre(wide), screen)
          cursor = log_cursor()
          machine.send_key("left")
          tray_menu(lambda menu: menu["opened"] == -1 and menu["selected"] == 5)
          elapse(MENU_OPEN / 1000 + 0.3)
          assert bar_state()["popout"]["menu"]["opened"] == -1
          assert "tray menu opening Wide" not in log_since(cursor)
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
          drawer = bar_state()["popout"]["rect"]
          pointer_to(menu["entries"][0], screen)
          # The first child menu once its card has taken its place on one side of the drawer.
          menu = tray_menu(lambda menu: menu["opened"] == 0 and menu["child"] is not None and len(menu["child"]["entries"]) == 4 and (abs(menu["card"]["x"] - (drawer["x"] + drawer["width"])) < 0.5 or abs(menu["card"]["x"] + menu["card"]["width"] - drawer["x"]) < 0.5))
          deep = menu["child"]["entries"][3]
          assert deep["text"] == "Alpha deep" and deep["children"] is True, deep
          pointer_to(deep, screen)
          # Beside the first child menu on the side that one went (left of the drawer here, where the screen ends first), its first entry level with Alpha deep, once the card takes its place.
          left = menu["card"]["x"] < drawer["x"]

          def beside(menu):
              inner, outer = menu["child"]["card"], menu["card"]
              return abs(inner["x"] + inner["width"] - outer["x"]) < 0.5 if left else abs(inner["x"] - (outer["x"] + outer["width"])) < 0.5

          menu = tray_menu(lambda menu: menu["child"] is not None and menu["child"]["opened"] == 3 and menu["child"]["child"] is not None and len(menu["child"]["child"]["entries"]) == 2 and beside(menu) and abs(menu["child"]["child"]["entries"][0]["y"] - deep["y"]) < 0.5)
          inner, outer = menu["child"]["card"], menu["card"]
          assert inner["x"] + inner["width"] <= drawer["x"] + 0.5 or inner["x"] >= drawer["x"] + drawer["width"] - 0.5, (inner, drawer)
          # The wallpaper shows at the cards' edges; its drift is paused while they are taken.
          ipc_void("background", "toggle")
          wait_ipc(lambda paused: paused != "", "background", "pausedScreens")
          pictures = [(card, wait_for_drawn(None, (card["x"], card["y"], card["width"], card["height"]))) for card in [outer, inner]]
          ipc_void("background", "toggle")
          pictures[-1][1].save(os.path.join(machine.out_dir, "bar-tray-menu.png"))
          for card, picture in pictures:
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

      with subtest("An IPC argument keeps its spaces, quotes, $ and leading dash"):
          # Strings.text names an unknown key in its error, so the shell's log shows the key exactly as it arrived.
          key = "-k  'q' \"$HOME\" $(id -u) end"
          cursor = log_cursor()
          machine.log(machine.succeed(ipc_command("background", "text", key)))
          wait_for_output(machine, log_since_cmd(cursor), lambda log: f'Strings: no zh_CN text for key "{key}"' in log, whole=True)

      with subtest("A window title is plain text, not markup"):
          markup = "ely<br>bar"
          machine.send_key("meta_l-5")
          wait_bar(lambda state: active_workspace(state) == 5)
          dispatch(f"""hl.dsp.exec_cmd("{FOOT} --title='{markup}' {SLEEP} infinity")""")
          wait_bar(lambda state: state["title"] == markup and state["titleLines"] == 1)

      with subtest("With six occupied workspaces the capsule shows the page of five that holds the active one, and a long title still ends before the tray (B5, B7)"):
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
          assert tray["width"] > 0 and title["x"] + title["width"] <= tray["x"] - GAP, (title, tray)
          check_bar(state)

      with subtest("Screenshot of the frame and bar with six workspaces, a long title, DND on and the wallpaper paused"):
          ipc_void("background", "toggle")
          pointer_to({"x": monitor()["width"] - 1, "y": monitor()["height"] - 1, "width": 0, "height": 0})
          wait_bar(lambda state: state["title"] == "W" * 200 and popout_closed(state))
          machine.screenshot(os.path.join(machine.out_dir, "bar.png"))

      with subtest("On the narrowest screen, 640 logical pixels at scale 2, with a long title and 13 tray programs, slots list fewer app icons, the same number in each, the tray folds into the more item, whose list scrolls to its last icon, and popouts stay on the screen; the wheel steps to the next workspace"):
          for workspace in [7, 8, 9, 10]:
              machine.send_key(f"meta_l-{workspace % 10}")
              wait_bar(lambda state: active_workspace(state) == workspace)
              for n in range(3):
                  dispatch(f'hl.dsp.exec_cmd("{FOOT} --app-id=ely-test-{workspace}-{n} {SLEEP} infinity")')
              # A window maps on the workspace active at that moment, so all three map before the next switch.
              wait_json("hyprctl -i 0 -j clients", lambda clients: sum(client["workspace"]["id"] == workspace for client in clients) == 3)
          machine.send_key("meta_l-6")
          wait_bar(lambda state: active_workspace(state) == 6)
          LONG_APP = "ely-test-6-" + "a" * 150
          for n in range(2):
              dispatch(f'hl.dsp.exec_cmd("{FOOT} --app-id={LONG_APP}-{n} --title={"W" * 200} {SLEEP} infinity")')
          wait_json("hyprctl -i 0 -j clients", lambda clients: sum(client["workspace"]["id"] == 6 for client in clients) == 3)
          state = wait_bar(lambda state: [slot["id"] for slot in state["workspaces"]["slots"]] == [6, 7, 8, 9, 10] and all(len(slot["apps"]) == 3 for slot in state["workspaces"]["slots"]) and capsule_settled(state) and state["title"] == "W" * 200)
          assert state["folding"] is False, state["tray"]
          # Long texts elide inside their popouts: the window's title and app ID, and a menu-less tray program's tooltip.
          before = [item["id"] for item in state["tray"]]
          dispatch(f'hl.dsp.exec_cmd("{TRAY_TEST} plain")')
          state = wait_bar(lambda state: len(state["tray"]) == 2)
          plain = next(item for item in state["tray"] if item["id"] not in before)
          for item, rect, button, long in [("window", state["rects"]["title"], "left", ["W" * 200, LONG_APP]), ("tray", plain, "right", [" ".join(["Plain"] * 60)])]:
              pointer_away()
              pointer_to(rect)
              press(button)
              wait_bar(lambda shown: shown["popout"]["shown"] is True and shown["popout"]["item"] == item and shown["popout"]["rect"]["height"] > 0 and shown["popout"]["resting"])
              check_lines(bar_state()["popout"], long)
          pointer_away()
          # Twelve more tray programs: more folded icons than the more item's popout has room for at 400 logical pixels high.
          for _ in range(12):
              dispatch(f'hl.dsp.exec_cmd("{TRAY_TEST}")')
          wait_bar(lambda state: len(state["tray"]) == 14)
          lua = 'hl.monitor({ output = "%s", mode = "1280x800@60", position = "0x0", scale = "2" })' % monitor()["name"]
          machine.log(machine.succeed(user_shell(f"hyprctl -i 0 eval {shlex.quote(lua)}")))
          wait_json("hyprctl -i 0 -j monitors", lambda monitors: [m["scale"] for m in monitors] == [2])
          state = wait_bar(lambda state: len({len(slot["apps"]) for slot in state["workspaces"]["slots"]}) == 1 and state["folding"] is True and capsule_settled(state))
          counts = {len(slot["apps"]) for slot in state["workspaces"]["slots"]}
          machine.log(f"app icons per slot: {counts}, capsule {state['rects']['workspaces']}, title {state['rects']['title']}, more {state['rects']['more']}")
          assert counts.pop() < 3, state["workspaces"]
          # The last icons fold, enough of them to pass the popout's room; the title keeps its least width while an icon stays beside the more item, then shrinks, to no line at all.
          folded = [item for item in state["tray"] if item["folded"]]
          assert len(folded) >= 10 and folded == state["tray"][len(state["tray"]) - len(folded):], state["tray"]
          assert state["titleLines"] <= 1 and (state["rects"]["title"]["width"] >= BAR["titleMinWidth"] - 0.5 or len(folded) == len(state["tray"])), (state["rects"]["title"], state["tray"])
          check_bar(state)
          slot, capsule = state["workspaces"]["slots"][0], state["workspaces"]["capsule"]
          assert (capsule["x"], capsule["width"]) == (slot["x"], slot["width"]), state["workspaces"]
          width, height = 1280 / 2, 800 / 2
          for item in ["more", "title"]:
              pointer_away()
              click(state["rects"][item])
              wait_bar(lambda shown: shown["popout"]["shown"] is True and shown["popout"]["item"] == {"more": "more", "title": "window"}[item] and shown["popout"]["rect"]["height"] > 0 and shown["popout"]["resting"])
              popout = bar_state()["popout"]
              rect = popout["rect"]
              check_lines(popout, {"more": [], "title": ["W" * 200]}[item])
              assert rect["x"] >= FRAME + 2 * RADIUS and rect["x"] + rect["width"] <= width - FRAME - 2 * RADIUS and rect["y"] + rect["height"] <= height - FRAME - 2 * RADIUS, rect
          # The more item's popout lists the folded icons; the last is past its room until the wheel scrolls the list, and a right click on it shows that program's menu there.
          pointer_away()
          click(state["rects"]["more"])
          popout = wait_bar(lambda shown: shown["popout"]["shown"] is True and shown["popout"]["item"] == "more" and len(shown["popout"]["more"]) == len(folded) and shown["popout"]["rect"]["height"] > 0 and shown["popout"]["resting"])["popout"]
          popout = bar_state()["popout"]
          assert [icon["id"] for icon in popout["more"]] == [item["id"] for item in folded], popout["more"]
          # The list's viewport: the drawer less its padding (Popout.qml's pad).
          top, bottom = popout["rect"]["y"] + TOKENS["space"]["lg"], popout["rect"]["y"] + popout["rect"]["height"] - TOKENS["space"]["lg"]
          assert popout["more"][-1]["y"] + popout["more"][-1]["height"] > bottom, (popout["more"][-1], popout["rect"])
          pointer_to(popout["more"][0])
          for _ in range(30):
              last = bar_state()["popout"]["more"][-1]
              if last["y"] + last["height"] <= bottom:
                  break
              press("wheel-down")
          # A press while the list still scrolls stops the scroll and reaches no icon, so the right click waits for two reads of one place.
          while (now := bar_state()["popout"]["more"][-1]) != last:
              last = now
          assert last["y"] + last["height"] <= bottom and last["y"] >= top, (last, popout["rect"])
          pointer_to(last)
          press("right")
          wait_bar(lambda shown: shown["popout"]["item"] == "tray" and len(shown["popout"]["menu"]["entries"]) > 0)
          # Pinned: hovering another item keeps the menu (D22 (8)).
          pointer_to(state["rects"]["volume"])
          elapse((MOTION["duration"]["tooltipDelay"] + MOTION["duration"]["fast"]) / 1000 + 1)
          popout = bar_state()["popout"]
          assert (popout["shown"], popout["item"]) == (True, "tray"), popout
          machine.send_key("esc")
          # 400 logical pixels wide: a tray program's menu stays on the screen, its entries inside the drawer (T27d2). The menu-less program goes, so each test icon left has a menu.
          machine.succeed("pkill -f 'ely-tray-test.py plain'")
          wait_bar(lambda state: len(state["tray"]) == 13)
          lua = 'hl.monitor({ output = "%s", mode = "1280x800@60", position = "0x0", scale = "3.2" })' % monitor()["name"]
          machine.log(machine.succeed(user_shell(f"hyprctl -i 0 eval {shlex.quote(lua)}")))
          wait_json("hyprctl -i 0 -j monitors", lambda monitors: [round(m["width"] / m["scale"]) for m in monitors] == [400])
          state = wait_bar(lambda state: state["folding"] is True and state["rects"]["session"]["x"] + state["rects"]["session"]["width"] <= 400 and popout_closed(state))
          click(state["rects"]["more"])
          wait_bar(lambda shown: shown["popout"]["shown"] is True and shown["popout"]["item"] == "more" and shown["popout"]["rect"]["height"] > 0 and shown["popout"]["resting"])
          popout = bar_state()["popout"]
          top, bottom = popout["rect"]["y"] + TOKENS["space"]["lg"], popout["rect"]["y"] + popout["rect"]["height"] - TOKENS["space"]["lg"]
          icon = next(icon for icon in popout["more"] if icon["id"] == "ely-tray-test" and icon["y"] >= top and icon["y"] + icon["height"] <= bottom)
          pointer_to(icon)
          press("right")
          wait_bar(lambda shown: shown["popout"]["item"] == "tray" and len(shown["popout"]["menu"]["entries"]) == 6 and shown["popout"]["resting"])
          popout = bar_state()["popout"]
          rect = popout["rect"]
          machine.log(f"tray menu at 400 wide: {json.dumps(popout)}")
          assert rect["x"] >= FRAME + 2 * RADIUS and rect["x"] + rect["width"] <= 400 - FRAME - 2 * RADIUS, rect
          assert all(rect["x"] <= entry["x"] and entry["x"] + entry["width"] <= rect["x"] + rect["width"] for entry in popout["menu"]["entries"]), (rect, popout["menu"]["entries"])
          machine.send_key("esc")
          lua = 'hl.monitor({ output = "%s", mode = "1280x800@60", position = "0x0", scale = "2" })' % monitor()["name"]
          machine.log(machine.succeed(user_shell(f"hyprctl -i 0 eval {shlex.quote(lua)}")))
          wait_json("hyprctl -i 0 -j monitors", lambda monitors: [m["scale"] for m in monitors] == [2])
          state = wait_bar(lambda state: state["rects"]["session"]["x"] + state["rects"]["session"]["width"] > 400 and capsule_settled(state))
          pointer_away()
          pointer_to(state["rects"]["workspaces"])
          press("wheel-down")
          wait_bar(lambda state: active_workspace(state) == 7 and capsule_settled(state))
          assert "Workspaces.qml" not in shell_log(), "the workspace capsule logged a warning"
      assert_shell_kept(machine)
    '';
  }
else
  null
