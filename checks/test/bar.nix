# Boots ely.desktop and checks the bar (docs/design.md section 7): its layer and exclusive zone, workspaces from real keys and the wheel, the window title, the clock, volume, network, battery and DND, and real mouse clicks on its entries.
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
in
if pkgs.stdenv.hostPlatform.isLinux then
  pkgs.testers.runNixOSTest {
    name = "bar";
    nodes.machine = {
      imports = [ desktop.node ];
      environment.systemPackages = [ pkgs.foot ];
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
      from typing import Any
      from PIL import Image

      ${desktop.pythonHelpers}
      ${desktop.ipcHelpers (lib.getExe' pkgs.quickshell "qs")}

      TOKENS = json.load(open("${../../design/tokens.json}"))
      STRINGS = json.load(open("${../../shell/strings/zh_CN.json}"))
      WPCTL = "${lib.getExe' pkgs.wireplumber "wpctl"}"
      NMCLI = "${lib.getExe' pkgs.networkmanager "nmcli"}"
      UPOWER = "${lib.getExe pkgs.upower}"
      FOOT = "${lib.getExe pkgs.foot}"
      SLEEP = "${lib.getExe' pkgs.coreutils "sleep"}"
      BAR_HEIGHT = TOKENS["size"]["bar"]["height"]
      # zh_CN weekday names for `date +%u` (1 is Monday), which common.format.weekday_short ("ddd") gives in zh_CN.
      WEEKDAYS = ["周一", "周二", "周三", "周四", "周五", "周六", "周日"]
      TITLE = "ely-bar-test"
      SLOT = TOKENS["size"]["bar"]["workspaceActive"]
      DOT = TOKENS["size"]["bar"]["workspaceDot"]

      def screen_state(output):
          screens = json.loads(output)
          assert len(screens) == 1, screens
          return screens[0]

      def wait_bar(predicate):
          state = screen_state(wait_ipc(lambda output: predicate(screen_state(output)), "bar", "state"))
          machine.log(f"bar: {json.dumps(state, ensure_ascii=False)}")
          return state

      def active_workspace(state):
          active = [dot["id"] for dot in state["workspaces"]["dots"] if dot["active"]]
          assert len(active) <= 1, state["workspaces"]
          return active[0] if active else None

      # Once its transition has ended the capsule sits centred on the active workspace's slot at full width; every dot keeps its size.
      def capsule_settled(state):
          dots, capsule = state["workspaces"]["dots"], state["workspaces"]["capsule"]
          assert all(dot["width"] == DOT for dot in dots), dots
          active = [dot for dot in dots if dot["active"]]
          return len(active) == 1 and capsule == {"visible": True, "x": active[0]["x"], "width": SLOT}

      def monitor():
          monitors = json.loads(machine.succeed(user_shell("hyprctl -i 0 -j monitors")))
          assert len(monitors) == 1, monitors
          return monitors[0]

      def wait_reserved_top(height):
          wait_json("hyprctl -i 0 -j monitors", lambda monitors: [m["reserved"] for m in monitors] == [[0, height, 0, 0]])

      # A real pointer: the VM's USB tablet, driven through QMP with absolute coordinates (0–0x7fff across the screen).
      # QMPSession.send declares its arguments as dict[str, str], but input-send-event takes a list of events.
      def send_events(events):
          qmp = machine.qmp_client
          assert qmp is not None
          arguments: Any = {"events": events}
          qmp.send("input-send-event", arguments)

      def pointer_to(rect):
          screen = monitor()
          x = (rect["x"] + rect["width"] / 2) * screen["scale"]
          y = (rect["y"] + rect["height"] / 2) * screen["scale"]
          events = [{"type": "abs", "data": {"axis": axis, "value": round(position / size * 0x7FFF)}} for axis, position, size in [("x", x, screen["width"]), ("y", y, screen["height"])]]
          send_events(events)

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

      with subtest("The ely-bar layer reserves exactly the bar height at the top"):
          layers = wait_json("hyprctl -i 0 -j layers", lambda layers: any(layer["namespace"] == "ely-bar" for screen in layers.values() for level in screen["levels"].values() for layer in level))
          machine.log(json.dumps(layers))
          wait_reserved_top(BAR_HEIGHT)
          state = wait_bar(lambda state: state["exclusiveZone"] == BAR_HEIGHT)
          assert state["rects"]["ai"]["y"] >= 0 and state["rects"]["ai"]["y"] + state["rects"]["ai"]["height"] <= BAR_HEIGHT, state["rects"]
          ipc_void("bar", "toggle")
          wait_reserved_top(0)
          ipc_void("bar", "toggle")
          wait_reserved_top(BAR_HEIGHT)

      with subtest("Without windows the title is bar.window.empty and no battery item shows"):
          wait_bar(lambda state: state["title"] == STRINGS["bar.window.empty"] and active_workspace(state) == 1)
          devices = machine.succeed(f"{UPOWER} -e").split()
          machine.log(f"upower devices: {devices}")
          assert not any("battery" in device for device in devices), devices
          state = wait_bar(lambda state: state["status"]["battery"]["visible"] is False)

      with subtest("Real workspace keys move the active workspace"):
          machine.send_key("meta_l-2")
          wait_bar(lambda state: active_workspace(state) == 2)
          machine.send_key("meta_l-1")
          wait_bar(lambda state: active_workspace(state) == 1 and [dot["id"] for dot in state["workspaces"]["dots"]] == [1])

      with subtest("A window's title shows while it is focused; an empty workspace shows bar.window.empty"):
          # A shell would set its own title; sleep keeps the one given.
          dispatch(f'hl.dsp.exec_cmd("{FOOT} --title={TITLE} {SLEEP} infinity")')
          window = wait_json("hyprctl -i 0 -j activewindow", lambda window: window.get("class") == "foot" and window["title"] == TITLE)
          wait_bar(lambda state: state["title"] == window["title"] and state["workspaces"]["dots"] == [{"id": 1, "active": True, "occupied": True, "x": SLOT / 2, "width": DOT}] and capsule_settled(state))
          machine.send_key("meta_l-2")
          wait_bar(lambda state: state["title"] == STRINGS["bar.window.empty"] and active_workspace(state) == 2)

      with subtest("The wheel over the workspaces moves to the neighbouring workspace"):
          state = wait_bar(lambda state: active_workspace(state) == 2 and capsule_settled(state) and state["workspaces"]["capsule"]["x"] == SLOT + TOKENS["space"]["xs"] + SLOT / 2)
          pointer_to(state["rects"]["workspaces"])
          press("wheel-up")
          wait_bar(lambda state: active_workspace(state) == 1 and state["title"] == TITLE and capsule_settled(state) and state["workspaces"]["capsule"]["x"] == SLOT / 2)

      with subtest("The clock shows the VM's time as common.format.time and the zh_CN weekday"):
          assert STRINGS["common.format.time"] == "HH:mm" and STRINGS["common.format.weekday_short"] == "ddd"
          date = "date '+%H:%M %u'"

          def clock_matches(output):
              before, state, after = output.split("\n")[:3]
              if before != after:
                  return False
              time, weekday = before.split()
              return screen_state(state)["clock"] == f"{time} {WEEKDAYS[int(weekday) - 1]}"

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
          pointer_to(state["rects"]["volume"])
          press("wheel-up")
          wait_bar(lambda state: state["status"]["volume"]["percent"] == 55)
          output = machine.succeed(user_shell(f"{WPCTL} get-volume @DEFAULT_AUDIO_SINK@"))
          assert output == "Volume: 0.55\n", repr(output)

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

      with subtest("Turning DND on adds its icon to the status area"):
          wait_bar(lambda state: state["status"]["dnd"] is False)
          ipc_void("notifications", "toggleDnd")
          wait_bar(lambda state: state["status"]["dnd"] is True)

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

      with subtest("With six occupied workspaces a long title still ends before the clock"):
          for workspace in [2, 3, 4, 6]:
              machine.send_key(f"meta_l-{workspace}")
              wait_bar(lambda state: active_workspace(state) == workspace)
              title = "W" * 200 if workspace == 6 else f"{TITLE}-{workspace}"
              dispatch(f'hl.dsp.exec_cmd("{FOOT} --title={title} {SLEEP} infinity")')
              wait_bar(lambda state: state["title"] == title)
          state = wait_bar(lambda state: [dot["id"] for dot in state["workspaces"]["dots"] if dot["occupied"]] == [1, 2, 3, 4, 5, 6] and capsule_settled(state))
          title, clock = state["rects"]["title"], state["rects"]["clock"]
          assert title["x"] + title["width"] <= clock["x"] - TOKENS["space"]["sm"], (title, clock)

      with subtest("Screenshot of the bar with six workspaces, a long title, DND on and the wallpaper paused"):
          ipc_void("background", "toggle")
          pointer_to({"x": 0, "y": monitor()["height"] / monitor()["scale"] - 1, "width": 0, "height": 0})
          wait_bar(lambda state: state["title"] == "W" * 200)
          full = os.path.join(os.environ["TMPDIR"], "full.png")
          machine.screenshot(full)
          picture = Image.open(full)
          screen = monitor()
          picture.crop((0, 0, screen["width"], round(BAR_HEIGHT * screen["scale"] * 3))).save(os.path.join(machine.out_dir, "bar.png"))
    '';
  }
else
  null
