# Boots ely.desktop and drives the control center (docs/design.md section 10): the bar's popout under the status capsule, its tabs and motion, opening by IPC and by the bar's status area, the AI panel closing it, the volume slider by mouse, keys, mute and wpctl, the Wi-Fi tile against nmcli and a refused switch, DND, Bluetooth and brightness without devices, Tab order, Esc and clicks outside.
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
  controlCenter = import ./lib/control-center.nix;
  ssid = "Ely 测试网络";
  # While this file exists polkit refuses Wi-Fi switching, so nmcli fails as with a real refusal.
  denyWifi = "/run/ely-test-deny-wifi";
in
if pkgs.stdenv.hostPlatform.isLinux then
  pkgs.testers.runNixOSTest {
    name = "control-center";
    nodes.machine = {
      imports = [ desktop.node ];
      # The VM has no sound card; a null sink gives the control center a default sink.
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
      # Two simulated radios: wlan0 for NetworkManager, wlan1 for an open access point.
      boot.kernelModules = [ "mac80211_hwsim" ];
      services.hostapd = {
        enable = true;
        radios.wlan1 = {
          band = "2g";
          channel = 6;
          countryCode = "US";
          networks.wlan1 = {
            inherit ssid;
            authentication.mode = "none";
          };
        };
      };
      # qemu-vm.nix turns wpa_supplicant off with mkVMOverride; NetworkManager needs it for wlan0.
      networking.wireless.enable = lib.mkOverride 0 true;
      networking.networkmanager = {
        unmanaged = [ "wlan1" ];
        settings.main.no-auto-default = "*";
        ensureProfiles.profiles.ely-test-wifi = {
          connection = {
            id = "ely-test-wifi";
            type = "wifi";
            interface-name = "wlan0";
          };
          wifi = {
            inherit ssid;
            mode = "infrastructure";
          };
          ipv4 = {
            method = "manual";
            address1 = "192.168.7.2/24";
          };
          ipv6.method = "disabled";
        };
      };
      security.polkit.extraConfig = ''
        polkit.addRule(function(action, subject) {
          if (action.id == "org.freedesktop.NetworkManager.enable-disable-wifi" && subject.user == "alice") {
            try {
              polkit.spawn(["${lib.getExe' pkgs.coreutils "test"}", "-e", "${denyWifi}"]);
              return polkit.Result.NO;
            } catch (absent) {
              return polkit.Result.YES;
            }
          }
        });
      '';
    };
    testScript = ''
      ${desktop.pythonHelpers}
      ${desktop.ipcHelpers (lib.getExe' pkgs.quickshell "qs")}
      ${controlCenter.pythonHelpers}
      import re
      import subprocess
      import time

      TOKENS = json.load(open("${../../design/tokens.json}"))
      STRINGS = json.load(open("${../../shell/strings/zh_CN.json}"))
      WPCTL = "${lib.getExe' pkgs.wireplumber "wpctl"}"
      PW_CLI = "${lib.getExe' pkgs.pipewire "pw-cli"}"
      NMCLI = "${lib.getExe' pkgs.networkmanager "nmcli"}"
      NOTIFY_SEND = "${lib.getExe' pkgs.libnotify "notify-send"}"
      SSID = "${ssid}"
      DENY_WIFI = "${denyWifi}"
      DISABLED = TOKENS["opacity"]["disabled"]
      PAD = TOKENS["space"]["lg"]
      BAR_HEIGHT = TOKENS["size"]["bar"]["height"]
      CORNER = TOKENS["size"]["frame"]["thickness"] + 2 * TOKENS["radius"]["frame"]
      TILE_RADIUS = TOKENS["size"]["controlCenter"]["tileHeight"] / 2
      NODE = "${lib.getExe pkgs.nodejs}"
      REFERENCE = "${../../tools/lib}/reference.mjs"

      # The bar popout's motions in the shell's log since `start` lines: kind, how it ended and its frames as [ms, reach, left, right].
      def popout_motions(start):
          log = "\n".join(log_lines("bar: popout ")[start:])
          return [(kind, how, json.loads(frames)) for kind, how, frames in re.findall(r"bar: popout (\w+) motion (\w+) at left -?\d+, right -?\d+, reach -?\d+; frames (\[.*\])", log)]

      # Judges recordings of the popout's bottom edge, [ms, reach] frames of one travel, by design.md 1.8 rule 6 for the liquid motion (tools/lib/reference.mjs judgeSpring).
      def judge(recordings, **options):
          script = f"const r = await import({json.dumps(REFERENCE)}); const input = JSON.parse(require('node:fs').readFileSync(0, 'utf8')); console.log(JSON.stringify(r.judgeSpring(input.recordings.map((frames) => frames.map((frame) => ({{ ms: frame[0], edge: frame[1] }}))), {{ ...input.options, spring: input.spring }})));"
          result = subprocess.run([NODE, "--input-type=commonjs", "-e", f"(async () => {{ {script} }})().catch((error) => {{ console.error(error); process.exitCode = 1; }})"], input=json.dumps({"recordings": recordings, "options": options, "spring": TOKENS["motion"]["spring"]}), capture_output=True, text=True)
          for frames in recordings:
              machine.log(f"control center motion: longest frame interval {max(b[0] - a[0] for a, b in zip(frames, frames[1:]))} ms: {frames}")
          assert result.returncode == 0, result.stderr.strip()
          verdict = json.loads(result.stdout)
          machine.log(f"control center motion: {json.dumps(verdict)}")
          assert verdict["failures"] == [], verdict

      # The popout holds the view under the status capsule, pinned, from the bar's bottom edge, its size the view's with the padding (C1).
      def check_placed(found):
          popout = bar()["popout"]
          screen = monitor()
          width = screen["width"] / screen["scale"]
          status = bar()["rects"]["status"]
          rect, view = popout["rect"], found["rects"]["view"]
          left = round(max(CORNER, min(width - CORNER - rect["width"], status["x"] + status["width"] / 2 - rect["width"] / 2)))
          assert popout["item"] == "control" and popout["pinned"] is True, popout
          assert rect["y"] == BAR_HEIGHT and rect["x"] == left, (rect, status)
          assert (rect["width"], rect["height"]) == (round(view["width"] + 2 * PAD), round(view["height"] + 2 * PAD)), (rect, view)

      def volume():
          return machine.succeed(user_shell(f"{WPCTL} get-volume @DEFAULT_AUDIO_SINK@"))

      def wifi_radio():
          return machine.succeed(f"{NMCLI} radio wifi").strip()

      start_all()
      wait_for_shell(machine)
      machine.wait_until_succeeds(user_shell(f"{WPCTL} inspect @DEFAULT_AUDIO_SINK@"), timeout=60)
      park_pointer()

      with subtest("control-center open grows the bar's popout under the status capsule, pinned, with PanelState.controlCenterOpen and without reserving space; close takes it back (C1)"):
          reserved = monitor()["reserved"]
          assert layers("ely-control-center") == []
          found = open_settled()
          check_placed(found)
          wait_ipc(lambda open: open == "true", "bar", "controlCenterOpen")
          assert monitor()["reserved"] == reserved, (monitor()["reserved"], reserved)
          close_gone()
          wait_ipc(lambda open: open == "false", "bar", "controlCenterOpen")
          assert monitor()["reserved"] == reserved

      with subtest("A real click on the bar's status area opens the control center and another closes it"):
          status = bar()["rects"]["status"]
          click(status)
          wait_state(lambda found: found["open"] and found["settled"])
          click(status)
          wait_state(lambda found: not found["shown"])
          park_pointer()

      with subtest("The AI panel opening closes the control center; the control center opens while the AI panel is open"):
          open_settled()
          ipc_void("ai-panel", "open")
          wait_state(lambda found: not found["open"] and not found["shown"])
          wait_ipc(lambda open: open == "true", "bar", "aiPanelOpen")
          open_settled()
          assert state()["open"] is True
          close_gone()
          ipc_void("ai-panel", "close")
          wait_ipc(lambda open: open == "false", "bar", "aiPanelOpen")

      with subtest("Four tabs; choosing one moves the popout to that page's size in one motion, its height and width changing together (C3)"):
          found = open_settled()
          assert found["tabs"] == ["overview", "media", "performance", "notifications"] and found["tab"] == "overview", found
          start = len(log_lines("bar: popout "))
          click(on_screen(found["rects"]["performance"]))
          found = wait_state(lambda found: found["tab"] == "performance" and found["settled"])
          check_placed(found)
          assert found["rects"]["page"]["height"] == 0, found["rects"]
          motions = popout_motions(start)
          machine.log(f"popout motions after the tab: {motions}")
          assert [motion[:2] for motion in motions] == [("move", "ended")], motions
          frames = motions[0][2]
          first, end = frames[0], frames[-1]
          assert any(frame[1] not in (first[1], end[1]) and frame[3] - frame[2] not in (first[3] - first[2], end[3] - end[2]) for frame in frames), frames
          click(on_screen(found["rects"]["overview"]))
          check_placed(wait_state(lambda found: found["tab"] == "overview" and found["settled"]))
          close_gone()

      with subtest("The tiles are capsules: their radius is half their height (C4)"):
          found = open_settled()
          assert all(found["tiles"][name]["radius"] == TILE_RADIUS for name in ("wifi", "bluetooth", "dnd")), found["tiles"]
          close_gone()

      with subtest("On a 640 by 400 screen a Wi-Fi error of many lines makes the overview scroll: the wheel scrolls it and the focused slider is scrolled into view"):
          set_scale(2)
          machine.succeed("printf '#!/bin/sh\\necho \"%s\" >&2\\nexit 1\\n' \"$(printf 'NetworkManager refused the request. %.0s' $(seq 30))\" > /run/ely-test-nmcli && chmod 755 /run/ely-test-nmcli")
          nmcli = replace_command("nmcli", "/run/ely-test-nmcli")
          found = open_settled()
          click(on_screen(found["rects"]["wifi"]))
          found = wait_state(lambda found: found["error"] != "" and found["settled"] and found["scroll"]["content"] > found["scroll"]["height"])
          assert found["scroll"]["y"] == 0, found["scroll"]
          pointer_at(*centre(on_screen(found["rects"]["pages"])))
          for _ in range(5):
              machine.send_monitor_command("mouse_move 0 0 -1")
          wait_state(lambda found: found["scroll"]["y"] > 0)
          for _ in range(5):
              machine.send_monitor_command("mouse_move 0 0 1")
          wait_state(lambda found: found["scroll"]["y"] == 0)
          # The second error, for the focus test, once the first has gone and the tile stays where the click goes.
          found = wait_state(lambda found: found["error"] == "" and found["settled"])
          click(on_screen(found["rects"]["wifi"]))
          wait_state(lambda found: found["error"] != "" and found["scroll"]["content"] > found["scroll"]["height"])
          found = tab_to("volume")
          pages, track = found["rects"]["pages"], found["rects"]["volumeTrack"]
          assert found["scroll"]["y"] > 0 and track["y"] >= pages["y"] and track["y"] + track["height"] <= pages["y"] + pages["height"], (found["scroll"], pages, track)
          restore_command(nmcli)
          machine.succeed("rm /run/ely-test-nmcli")
          wait_state(lambda found: found["error"] == "")
          close_gone()
          set_scale(1)
          park_pointer()

      # Waits until the bar popout's kind motion has ended after the first start of the popout's log lines.
      def wait_motion_ended(start, kind):
          wait_for_output(machine, user_shell(qs_line("log", "--no-color")), lambda output: f"bar: popout {kind} motion ended" in "\n".join([line for line in output.splitlines() if "bar: popout " in line][start:]))

      with subtest("Pinning while the volume icon's hover popout still grows: the move waits for a frame presented at the pinned size; a move without a new surface size waits for none"):
          icon = bar()["rects"]["volume"]
          screen = monitor()
          pinned = round(screen["height"] / screen["scale"])
          moves: list[list[list[int]]] = []
          # Moves with a tick that found the surface already at the pinned size but no frame presented at it yet, which the clock waited for.
          caught = 0
          # The click lands while the volume popout's opening runs; a try whose click came after the opening ended is set aside.
          for _ in range(20):
              start = len(log_lines("bar: popout "))
              pointer_at(*centre(icon))
              time.sleep((TOKENS["motion"]["duration"]["tooltipDelay"] + 200) / 1000)
              button(True)
              button(False)
              wait_state(lambda found: found["open"] and found["settled"])
              text = "\n".join(log_lines("bar: popout ")[start:])
              motions = popout_motions(start)
              park_pointer()
              close_gone()
              if "popout open motion interrupted" not in text:
                  continue
              machine.log(text)
              requested = text.index("popout move motion starts from")
              began = re.search(r"popout move motion starts \d+ ms after it was asked for, once the surface was drawn at (\d+) px", text[requested:])
              assert began is not None and int(began.group(1)) == pinned, text
              # A first tick after the frame at the pinned size was out finds nothing to wait for.
              waits = text[requested : requested + began.start()]
              caught += any(int(last) != pinned for last in re.findall(rf"waits for a frame at {pinned} px; the surface is at {pinned} px, its last frame at (\d+) px", waits))
              moves.append([frame[:2] for kind, how, frames in motions if (kind, how) == ("move", "ended") for frame in frames])
              if len(moves) == 5:
                  break
          else:
              raise AssertionError(f"only {len(moves)} of 20 clicks came while the volume popout opened")
          # With the frame guard off this never happens (T29: the configure came first in 4 of 5 moves).
          assert caught > 0, "no move found the surface at its pinned size before its first frame there"
          # Logged, not judged: the ticks' intervals stayed as short with the frame guard off (TASKS.md T29).
          machine.log(f"first frame intervals of the moves: {sorted(frames[1][0] - frames[0][0] for frames in moves)} ms")
          start = len(log_lines("bar: popout "))
          pointer_at(*centre(icon))
          wait_motion_ended(start, "open")
          pointer_at(*centre(bar()["rects"]["ai"]))
          wait_motion_ended(start, "move")
          # Back to the volume icon: the surface is already as deep as its popout needs.
          start = len(log_lines("bar: popout "))
          pointer_at(*centre(icon))
          wait_motion_ended(start, "move")
          text = "\n".join(log_lines("bar: popout ")[start:])
          assert "popout move motion starts from" in text and "motion waits for a frame" not in text, text
          start = len(log_lines("bar: popout "))
          park_pointer()
          wait_motion_ended(start, "close")

      with subtest("Opening and closing the control center: the popout's bottom edge moves on the spring by rule 6 (C7)"):
          opens: list[list[list[int]]] = []
          closes: list[list[list[int]]] = []
          # Rule 6 sets aside recordings with a frame interval over 20 ms; about half of the openings here have one at their first moving frame (TASKS.md T29), so 20 leave enough.
          for _ in range(20):
              start = len(log_lines("bar: popout "))
              found = open_settled()
              close_gone()
              motions = popout_motions(start)
              assert [motion[:2] for motion in motions] == [("open", "ended"), ("close", "ended")], motions
              opens.append([frame[:2] for frame in motions[0][2]])
              closes.append([frame[:2] for frame in motions[1][2]])
          screen = monitor()
          bound = round(screen["height"] / screen["scale"] - BAR_HEIGHT - CORNER)
          judge(opens, roomPx=bound - opens[0][-1][1])
          judge(closes, closing=True)

      with subtest("Dragging the volume slider with the mouse sets the sink's volume as it moves, in whole percent"):
          machine.succeed(user_shell(f"{WPCTL} set-mute @DEFAULT_AUDIO_SINK@ 0 && {WPCTL} set-volume @DEFAULT_AUDIO_SINK@ 0.5"))
          found = open_settled()
          found = wait_state(lambda found: found["volume"]["available"] and found["volume"]["percent"] == 50 and abs(found["volume"]["thumb"] - 50) < 0.5)
          track = on_screen(found["rects"]["volumeTrack"])
          y = track["y"] + track["height"] / 2
          pointer_at(track["x"] + track["width"] * 0.5, y)
          button(True)
          for target in [45, 40, 35, 30]:
              pointer_at(track["x"] + track["width"] * target / 100, y)
              wait_state(lambda found: found["volume"]["dragging"] and found["volume"]["percent"] == target)
              wait_for_output(machine, user_shell(f"{WPCTL} get-volume @DEFAULT_AUDIO_SINK@"), lambda output: output == f"Volume: {target / 100:.2f}\n")
          button(False)
          found = wait_state(lambda found: not found["volume"]["dragging"])
          assert found["volume"]["percent"] == 30 and found["volume"]["valueText"] == STRINGS["common.percent"].replace("{value}", "30"), found["volume"]
          assert volume() == "Volume: 0.30\n", volume()
          park_pointer()

      with subtest("Tab reaches the tab row, the Wi-Fi tile, the DND tile and the volume slider in turn; Bluetooth and brightness are unavailable and skipped"):
          wait_state(lambda found: found["active"])
          seen: list[str] = []
          for _ in range(5):
              machine.send_key("tab")
              seen.append(wait_state(lambda found: found["focused"] != (seen[-1] if seen else ""))["focused"])
          assert seen == ["tabs", "wifi", "dnd", "volume", "tabs"], seen

      with subtest("Right and Left on the focused tab row switch tabs, and stop at the first tab (section 10)"):
          machine.send_key("right")
          wait_state(lambda found: found["tab"] == "media" and found["focused"] == "tabs")
          machine.send_key("left")
          machine.send_key("left")
          wait_state(lambda found: found["tab"] == "overview" and found["settled"])
          assert state()["focused"] == "tabs"

      with subtest("Left and Right on the focused volume slider step the volume by 5%"):
          for _ in range(3):
              machine.send_key("tab")
          wait_state(lambda found: found["focused"] == "volume")
          machine.send_key("right")
          wait_state(lambda found: found["volume"]["percent"] == 35)
          assert volume() == "Volume: 0.35\n", volume()
          machine.send_key("left")
          machine.send_key("left")
          wait_state(lambda found: found["volume"]["percent"] == 25)
          assert volume() == "Volume: 0.25\n", volume()

      with subtest("Clicking the volume icon mutes and unmutes; a mute shows volume_off and control.volume.muted"):
          found = state()
          click(on_screen(found["rects"]["volumeIcon"]))
          wait_for_output(machine, user_shell(f"{WPCTL} get-volume @DEFAULT_AUDIO_SINK@"), lambda output: output == "Volume: 0.25 [MUTED]\n")
          found = wait_state(lambda found: found["volume"]["muted"])
          assert found["volume"]["glyph"] == "volume_off" and found["volume"]["valueText"] == STRINGS["control.volume.muted"], found["volume"]
          click(on_screen(found["rects"]["volumeIcon"]))
          wait_for_output(machine, user_shell(f"{WPCTL} get-volume @DEFAULT_AUDIO_SINK@"), lambda output: output == "Volume: 0.25\n")
          wait_state(lambda found: not found["volume"]["muted"] and found["volume"]["glyph"] == "volume_down")
          park_pointer()

      with subtest("A volume change from wpctl moves the slider's value and thumb"):
          machine.succeed(user_shell(f"{WPCTL} set-volume @DEFAULT_AUDIO_SINK@ 0.8"))
          found = wait_state(lambda found: found["volume"]["percent"] == 80 and abs(found["volume"]["thumb"] - 80) < 0.5)
          assert found["volume"]["glyph"] == "volume_up", found["volume"]

      with subtest("A volume above 100% from wpctl shows its value while the thumb and fill stay at the track's end"):
          machine.succeed(user_shell(f"{WPCTL} set-volume @DEFAULT_AUDIO_SINK@ 1.3"))
          found = wait_state(lambda found: found["volume"]["percent"] == 130 and abs(found["volume"]["thumb"] - 100) < 0.5 and abs(found["volume"]["fill"] - 100) < 0.5)
          assert found["volume"]["valueText"] == STRINGS["common.percent"].replace("{value}", "130"), found["volume"]
          machine.succeed(user_shell(f"{WPCTL} set-volume @DEFAULT_AUDIO_SINK@ 0.8"))
          wait_state(lambda found: found["volume"]["percent"] == 80 and abs(found["volume"]["thumb"] - 80) < 0.5)

      with subtest("The Wi-Fi tile shows the connected network, switches the radio off and on, and follows nmcli"):
          machine.wait_until_succeeds(f"{NMCLI} -t -f GENERAL.STATE device show wlan0 | grep -q '(connected)'", timeout=120)
          connected = STRINGS["control.wifi.connected"].replace("{ssid}", SSID)
          found = wait_state(lambda found: found["tiles"]["wifi"] == {"available": True, "on": True, "glyph": "wifi", "label": STRINGS["control.wifi.label"], "detail": connected, "opacity": 1, "radius": TILE_RADIUS, "tooltip": ""})
          click(on_screen(found["rects"]["wifi"]))
          wait_for_output(machine, "true", lambda _: wifi_radio() == "disabled")
          wait_state(lambda found: found["tiles"]["wifi"]["on"] is False and found["tiles"]["wifi"]["glyph"] == "wifi_off" and found["tiles"]["wifi"]["detail"] == STRINGS["control.wifi.off"])
          click(on_screen(found["rects"]["wifi"]))
          wait_for_output(machine, "true", lambda _: wifi_radio() == "enabled")
          wait_state(lambda found: found["tiles"]["wifi"]["on"] is True)
          machine.succeed(f"{NMCLI} radio wifi off")
          wait_state(lambda found: found["tiles"]["wifi"]["on"] is False and found["tiles"]["wifi"]["detail"] == STRINGS["control.wifi.off"])
          machine.succeed(f"{NMCLI} radio wifi on")
          wait_state(lambda found: found["tiles"]["wifi"]["detail"] == connected)
          park_pointer()

      with subtest("A refused Wi-Fi switch leaves the tile as it was and shows control.wifi.error with NetworkManager's message until motion.duration.errorHold has passed"):
          machine.succeed(f"touch {DENY_WIFI}")
          found = state()
          click(on_screen(found["rects"]["wifi"]))
          prefix = STRINGS["control.wifi.error"].split("{detail}")[0]
          found = wait_state(lambda found: found["error"].startswith(prefix) and len(found["error"]) > len(prefix) and not found["wifiSwitching"])
          assert found["tiles"]["wifi"]["on"] is True and wifi_radio() == "enabled", found["tiles"]["wifi"]
          wait_state(lambda found: found["error"] == "")
          machine.succeed(f"rm {DENY_WIFI}")
          park_pointer()

      with subtest("An nmcli that cannot start leaves the tile as it was and shows control.wifi.error without a detail"):
          started = len(log_lines("control-center: nmcli did not start"))
          nmcli = break_command("nmcli")
          found = state()
          click(on_screen(found["rects"]["wifi"]))
          found = wait_state(lambda found: found["error"] == STRINGS["control.wifi.error"].replace("{detail}", "") and not found["wifiSwitching"])
          assert found["tiles"]["wifi"]["on"] is True, found["tiles"]["wifi"]
          restore_command(nmcli)
          assert len(log_lines("control-center: nmcli did not start")) == started + 1
          assert wifi_radio() == "enabled"
          wait_state(lambda found: found["error"] == "")
          park_pointer()

      with subtest("The DND tile turns DND on: the bar shows its icon and a notification brings no bubble; clicking again turns it off"):
          found = state()
          assert found["tiles"]["dnd"]["detail"] == STRINGS["control.dnd.off"], found["tiles"]["dnd"]
          click(on_screen(found["rects"]["dnd"]))
          wait_state(lambda found: found["tiles"]["dnd"]["on"] is True and found["tiles"]["dnd"]["detail"] == STRINGS["control.dnd.on"])
          assert prop("notifications", "dnd") == "true"
          wait_for_output(machine, "true", lambda _: bar()["status"]["dnd"] is True)
          history = int(prop("notifications", "historyCount"))
          machine.succeed(user_shell(shlex.join([NOTIFY_SEND, "--app-name", "Ely Test", "勿扰时的通知"])))
          wait_for_output(machine, "true", lambda _: prop("notifications", "historyCount") == str(history + 1))
          assert prop("notifications", "popupCount") == "0"
          assert layers("ely-notifications") == []
          click(on_screen(found["rects"]["dnd"]))
          wait_state(lambda found: found["tiles"]["dnd"]["on"] is False)
          assert prop("notifications", "dnd") == "false"
          park_pointer()

      with subtest("Without an adapter the Bluetooth tile stays in place, dimmed, with control.bluetooth.unavailable as its state and tool tip; without a backlight the brightness row shows control.brightness.unavailable"):
          found = state()
          unavailable = STRINGS["control.bluetooth.unavailable"]
          assert found["tiles"]["bluetooth"] == {"available": False, "on": False, "glyph": "bluetooth_disabled", "label": STRINGS["control.bluetooth.label"], "detail": unavailable, "opacity": DISABLED, "radius": TILE_RADIUS, "tooltip": ""}, found["tiles"]["bluetooth"]
          pointer_at(*centre(on_screen(found["rects"]["bluetooth"])))
          wait_state(lambda found: found["tiles"]["bluetooth"]["tooltip"] == unavailable)
          park_pointer()
          assert found["brightness"] == {"available": False, "percent": 0, "muted": False, "glyph": "brightness_medium", "iconOpacity": DISABLED, "valueText": STRINGS["control.brightness.unavailable"], "dragging": False, "thumb": 0, "fill": 0}, found["brightness"]

      with subtest("Esc closes the control center"):
          wait_state(lambda found: found["active"])
          machine.send_key("esc")
          wait_state(lambda found: not found["open"] and not found["shown"])

      with subtest("A click outside the popout closes the control center"):
          found = open_settled()
          drawer = on_screen(found["rects"]["view"])
          pointer_at(drawer["x"] / 2, drawer["y"] + drawer["height"] / 2)
          button(True)
          button(False)
          wait_state(lambda found: not found["open"] and not found["shown"])
          park_pointer()

      with subtest("Screenshot of the open control center with the wallpaper paused"):
          ipc_void("background", "toggle")
          machine.succeed(user_shell(f"{WPCTL} set-volume @DEFAULT_AUDIO_SINK@ 0.62"))
          open_settled()
          wait_state(lambda found: found["volume"]["percent"] == 62 and abs(found["volume"]["thumb"] - 62) < 0.5 and found["tiles"]["wifi"]["on"])
          machine.screenshot("control-center")
          close_gone()
          ipc_void("background", "toggle")

      # The shell's warnings name the QML file they come from; a key reaching a control without its device ends in one.
      def module_warnings():
          return len(log_lines("/modules/control-center/"))

      with subtest("A tile that has the keyboard focus loses it and takes no keys once its device is gone"):
          open_settled()
          tab_to("wifi")
          warnings = module_warnings()
          machine.succeed("systemctl stop hostapd.service && rmmod mac80211_hwsim")
          wait_state(lambda found: found["tiles"]["wifi"]["available"] is False and found["focused"] == "")
          machine.send_key("spc")
          machine.send_key("ret")
          # Tab is handled after them, so its focus change means they were handled too; Tab starts again at the tab row.
          machine.send_key("tab")
          wait_state(lambda found: found["focused"] == "tabs")
          # The unavailable Wi-Fi tile is skipped.
          machine.send_key("tab")
          wait_state(lambda found: found["focused"] == "dnd")
          assert module_warnings() == warnings, log_lines("/modules/control-center/")[warnings:]
          assert state()["error"] == ""

      with subtest("A slider that has the keyboard focus loses it and takes no keys once its device is gone"):
          tab_to("volume")
          warnings = module_warnings()
          sink = machine.succeed(user_shell(f"{WPCTL} inspect @DEFAULT_AUDIO_SINK@")).split(",")[0].removeprefix("id ")
          machine.succeed(user_shell(f"{PW_CLI} destroy {sink}"))
          wait_state(lambda found: found["volume"]["available"] is False and found["focused"] == "")
          machine.send_key("right")
          machine.send_key("left")
          machine.send_key("tab")
          wait_state(lambda found: found["focused"] == "tabs")
          machine.send_key("tab")
          wait_state(lambda found: found["focused"] == "dnd")
          assert module_warnings() == warnings, log_lines("/modules/control-center/")[warnings:]
      assert_shell_kept(machine)
    '';
  }
else
  null
