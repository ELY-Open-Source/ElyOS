# Boots ely.desktop and drives the control center (docs/design.md section 10): the bar's popout under the status capsule, its tabs and motion, the media card and page against a test MPRIS player, the calendar, the resource rings and gauges, the notifications page, opening by IPC and by the bar's status area, the AI panel closing it, the volume slider by mouse, keys, mute and wpctl, the Wi-Fi tile against nmcli and a refused switch, DND, Bluetooth and brightness without devices, Tab order, Esc and clicks outside.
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
  controlCenter = import ./lib/control-center.nix;
  mprisTest = import ./lib/mpris-test.nix { inherit pkgs; };
  ssid = "Ely 测试网络";
  # While this file exists polkit refuses Wi-Fi switching, so nmcli fails as with a real refusal.
  denyWifi = "/run/ely-test-deny-wifi";
in
if pkgs.stdenv.hostPlatform.isLinux then
  pkgs.testers.runNixOSTest {
    name = "control-center";
    nodes.machine = {
      imports = [ desktop.node ];
      # An error stays past every read of the control center while it shows; on a loaded host those take longer than the token's 5 s (TASKS.md T77g).
      ely.desktop.tokens = lib.mkForce (
        lib.recursiveUpdate (lib.importJSON ../../design/tokens.json) {
          motion.duration.errorHold = 30000;
        }
      );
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
      from contextlib import ExitStack, contextmanager

      ${desktop.pythonHelpers}
      ${desktop.ipcHelpers}
      ${desktop.pointerHelpers}
      ${controlCenter.pythonHelpers}

      TOKENS = json.load(open("${../../design/tokens.json}"))
      ${desktop.motionHelpers (lib.getExe pkgs.nodejs)}
      STRINGS = json.load(open("${../../shell/strings/zh_CN.json}"))
      WPCTL = "${lib.getExe' pkgs.wireplumber "wpctl"}"
      PW_CLI = "${lib.getExe' pkgs.pipewire "pw-cli"}"
      NMCLI = "${lib.getExe' pkgs.networkmanager "nmcli"}"
      NOTIFY_SEND = "${lib.getExe' pkgs.libnotify "notify-send"}"
      MPRIS_TEST = "${mprisTest}"
      SSID = "${ssid}"
      DENY_WIFI = "${denyWifi}"
      DISABLED = TOKENS["opacity"]["disabled"]
      PAD = TOKENS["space"]["lg"]
      BAR_HEIGHT = TOKENS["size"]["bar"]["height"]
      CORNER = TOKENS["size"]["frame"]["thickness"] + 2 * TOKENS["radius"]["frame"]
      TILE_RADIUS = TOKENS["size"]["controlCenter"]["tileHeight"] / 2

      # The bar popout's motions in the shell's log since `start` lines: kind, how it ended and its frames as [ms, reach, left, right].
      def motions_since(start):
          return popout_motions("\n".join(log_lines("bar: popout ")[start:]))

      # The popout holds the view under the status capsule, pinned, from the bar's bottom edge, its size the view's with the padding (C1).
      def check_placed(found):
          popout = bar_state()["popout"]
          screen = monitor()
          width = screen["width"] / screen["scale"]
          status = bar_state()["rects"]["status"]
          rect, view = popout["rect"], found["rects"]["view"]
          left = round(max(CORNER, min(width - CORNER - rect["width"], status["x"] + status["width"] / 2 - rect["width"] / 2)))
          assert popout["item"] == "control" and popout["shown"] is True, popout
          assert rect["y"] == BAR_HEIGHT and rect["x"] == left, (rect, status)
          assert (rect["width"], rect["height"]) == (round(view["width"] + 2 * PAD), round(view["height"] + 2 * PAD)), (rect, view)

      # A tile as the reader gives it, without whether the pointer is on it.
      def without_hover(tile):
          return {key: value for key, value in tile.items() if key != "hovered"}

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
          resources = state()["resources"]
          assert resources["memory"] is None and resources["storage"] is None, f"the resources were read before the control center first opened: {resources}"
          found = open_settled()
          check_placed(found)
          wait_ipc(lambda open: open == "true", "bar", "controlCenterOpen")
          assert monitor()["reserved"] == reserved, (monitor()["reserved"], reserved)
          close_gone()
          wait_ipc(lambda open: open == "false", "bar", "controlCenterOpen")
          assert monitor()["reserved"] == reserved

      with subtest("A real click on the bar's status area opens the control center and another closes it"):
          status = bar_state()["rects"]["status"]
          click(status)
          wait_state(lambda found: found["open"] and found["settled"])
          click(status)
          wait_state(lambda found: not found["shown"])
          park_pointer()

      with subtest("The AI panel opening closes the control center, and the control center opening closes the AI panel"):
          open_settled()
          ipc_void("ai-panel", "open")
          wait_state(lambda found: not found["open"] and not found["shown"])
          wait_ipc(lambda open: open == "true", "bar", "aiPanelOpen")
          wait_for_output(machine, "true", lambda _: bar_state()["popout"]["item"] == "chat")
          check_placed(open_settled())
          wait_ipc(lambda open: open == "false", "bar", "aiPanelOpen")
          close_gone()

      with subtest("Four tabs; choosing one moves the popout to that page's size in one motion, its height and width changing together (C3)"):
          found = open_settled()
          assert found["tabs"] == ["overview", "media", "performance", "notifications"] and found["tab"] == "overview", found
          start = len(log_lines("bar: popout "))
          click(on_screen(found["rects"]["performance"]))
          found = wait_state(lambda found: found["tab"] == "performance" and found["settled"])
          check_placed(found)
          motions = motions_since(start)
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
          content = found["scroll"]["content"]
          click(on_screen(found["rects"]["wifi"]))
          found = wait_state(lambda found: found["error"] != "" and found["settled"] and found["scroll"]["content"] > found["scroll"]["height"])
          assert found["scroll"]["y"] == 0, found["scroll"]
          pointer_at(*centre(on_screen(found["rects"]["pages"])))
          for _ in range(5):
              machine.send_monitor_command("mouse_move 0 0 -1")
          wait_state(lambda found: found["scroll"]["y"] > 0)
          # The wheel flicks, and the page may still move down when the first notch up arrives; twice as many notches up reach the top.
          for _ in range(10):
              machine.send_monitor_command("mouse_move 0 0 1")
          wait_state(lambda found: found["scroll"]["y"] == 0)
          # The second error, for the focus test, once the first has gone and the page has shrunk with it, a frame later: the tile stays where the click goes.
          found = wait_state(lambda found: found["error"] == "" and found["settled"] and found["scroll"]["content"] == content)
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

      # Hyprland stands still inside, and the wallpaper does not drift. A timer lets Hyprland go on should the shell not answer; it is gone afterwards, so that it cannot end the next standstill.
      @contextmanager
      def standstill():
          with ExitStack() as undo:
              ipc_void("background", "toggle")
              undo.callback(ipc_void, "background", "toggle")
              machine.succeed(f"systemd-run --quiet --unit=ely-test-go-on --on-active=20 --timer-property=RemainAfterElapse=yes kill -CONT {compositor}")
              undo.callback(machine.succeed, "systemctl stop ely-test-go-on.timer")
              undo.callback(machine.succeed, f"kill -CONT {compositor}")
              machine.succeed(f"kill -STOP {compositor}")
              yield
              status, fired = machine.execute("systemctl show -P LastTriggerUSec ely-test-go-on.timer")
              machine.log(f"the timer ended the standstill at: {fired.strip() or 'never'} (exit {status})")

      with subtest("Opened while Hyprland gives the popout's surface no frame for 5 s, the control center opens once it does (TASKS.md T77f)"):
          compositor = json.loads(machine.succeed(user_shell("hyprctl -j instances")))[0]["pid"]
          # The shell does not always run its animations while Hyprland stands still; an opening whose wait was logged as late shows they did.
          for _ in range(5):
              start = len(log_lines("bar: popout "))
              with standstill():
                  ipc_void("control-center", "open")
                  elapse(5)
              wait_motion_ended(start, "open")
              text = "\n".join(line for line in log_lines("bar: popout ")[start:] if "motion waits" not in line)
              # The motion asked for is the one that opens it, however late; one given up and asked for again starts at once.
              began = re.findall(r"popout open motion starts (\d+) ms after it was asked for", text)
              late = "open motion still waits for a frame" in text
              assert len(began) == 1 and (int(began[0]) > 1000 or not late), text
              wait_state(lambda found: found["open"] and found["settled"])
              close_gone()
              if late:
                  break
          else:
              raise AssertionError("no opening of 5 waited past its limit")

      with subtest("Closed before Hyprland gave the popout's surface its first frame, the control center is gone at once and opens again (TASKS.md T77f)"):
          # An opening Hyprland still drew, or a shell that ran again only with Hyprland, does not show the case.
          for _ in range(5):
              start = len(log_lines("bar: popout "))
              with standstill():
                  ipc_void("control-center", "open")
                  ipc_void("control-center", "close")
                  popout = bar_state()["popout"]
                  # Read after the popout: still stopped now, Hyprland was so all along.
                  stopped = machine.succeed(f"sed 's/.*) //' /proc/{compositor}/stat").startswith("T")
              undrawn = stopped and any("closed before it was drawn" in line for line in log_lines("bar: popout ")[start:])
              if undrawn:
                  assert popout["engaged"] is False and popout["item"] == "", popout
              wait_for_output(machine, "true", lambda _: bar_state()["popout"]["engaged"] is False)
              open_settled()
              close_gone()
              if undrawn:
                  break
          else:
              raise AssertionError("no closing of 5 came before the first frame")

      with subtest("Taken from the AI panel before anything of it was drawn, the opening popout stays under the control center's place (TASKS.md T77i)"):
          for _ in range(5):
              start = len(log_lines("bar: popout "))
              with standstill():
                  ipc_void("ai-panel", "open")
                  ipc_void("control-center", "open")
              check_placed(wait_state(lambda found: found["open"] and found["settled"]))
              motions = motions_since(start)
              undrawn = motions[0] == ("open", "interrupted", [])
              if undrawn:
                  kind, how, frames = motions[1]
                  assert (kind, how) == ("open", "ended") and len({tuple(frame[2:]) for frame in frames}) == 1, motions
              close_gone()
              if undrawn:
                  break
          else:
              raise AssertionError("no opening of 5 was taken over before it was drawn")

      with subtest("A click opens the weather popout once a frame at the pinned size is presented; a move from it to the control center, without a new surface size, waits for none (D26)"):
          weather, status = bar_state()["rects"]["weather"], bar_state()["rects"]["status"]
          screen = monitor()
          pinned = round(screen["height"] / screen["scale"])
          opens: list[list[list[int]]] = []
          # Openings with a tick that found the surface already at the pinned size but no frame presented at it yet, which the clock waited for.
          caught = 0
          for _ in range(5):
              start = len(log_lines("bar: popout "))
              pointer_at(*centre(weather))
              button(True)
              button(False)
              wait_motion_ended(start, "open")
              text = "\n".join(log_lines("bar: popout ")[start:])
              began = re.search(r"popout open motion starts \d+ ms after it was asked for, once the surface was drawn at (\d+) px and presented a frame at (\d+) px", text)
              assert began is not None and int(began.group(1)) == pinned and int(began.group(2)) == pinned, text
              caught += any(int(last) != pinned for last in re.findall(rf"waits for a frame at {pinned} px; the surface is at {pinned} px, its last frame at (\d+) px", text[: began.start()]))
              opens.append([frame[:2] for kind, how, frames in motions_since(start) if (kind, how) == ("open", "ended") for frame in frames])
              machine.send_key("esc")
              wait_for_output(machine, "true", lambda _: bar_state()["popout"]["item"] == "")
          # Logged, not judged: whether a tick falls between the surface's resize and its first frame there is the host's timing (1 of 11 alone, 0 of 20 in a full verify, TASKS.md T58a); tools/lib/bar-motion.test.mjs asserts the guard on surfaceReady.
          machine.log(f"{caught} of {len(opens)} openings waited for a frame at the pinned size")
          # Logged, not judged: the ticks' intervals stayed as short with the frame guard off (TASKS.md T29).
          machine.log(f"first frame intervals of the openings: {sorted(frames[1][0] - frames[0][0] for frames in opens)} ms")
          start = len(log_lines("bar: popout "))
          pointer_at(*centre(weather))
          button(True)
          button(False)
          wait_motion_ended(start, "open")
          start = len(log_lines("bar: popout "))
          pointer_at(*centre(status))
          button(True)
          button(False)
          wait_motion_ended(start, "move")
          text = "\n".join(log_lines("bar: popout ")[start:])
          assert "popout move motion starts from" in text and "motion waits for a frame" not in text, text
          close_gone()
          park_pointer()

      with subtest("Opening and closing the control center: the popout's bottom edge moves on the spring by rule 6 (C7)"):
          ipc_void("background", "toggle")
          opens: list[list[list[int]]] = []
          closes: list[list[list[int]]] = []
          screen = monitor()
          bound = round(screen["height"] / screen["scale"] - BAR_HEIGHT - CORNER)
          # D25: rule 6 sets aside recordings with a frame interval over 20 ms; about half of the openings here have one at their first moving frame (TASKS.md T29), so batches of 10 until 5 of each are usable, at most 100 (one run kept 8 openings of 40); a direction's first verdict is final.
          judged, excluded = set(), {"open": 0, "close": 0}
          while True:
              for _ in range(10):
                  start = len(log_lines("bar: popout "))
                  found = open_settled()
                  close_gone()
                  motions = motions_since(start)
                  assert [motion[:2] for motion in motions] == [("open", "ended"), ("close", "ended")], motions
                  opens.append([frame[:2] for frame in motions[0][2]])
                  closes.append([frame[:2] for frame in motions[1][2]])
              for name, recordings, options in [("open", opens, {"roomPx": bound - opens[0][-1][1]}), ("close", closes, {"closing": True})]:
                  if name in judged:
                      continue
                  verdict, total = judge(recordings, **options)
                  machine.log(f"control center {name}: batch {len(recordings) // 10} excluded {total - excluded[name]} of 10")
                  excluded[name] = total
                  if verdict is not None:
                      assert verdict["failures"] == [], (name, verdict)
                      judged.add(name)
              if len(judged) == 2 or len(opens) >= 100:
                  break
          assert len(judged) == 2, f"fewer than 5 usable recordings in {len(opens)}: {judged}"
          ipc_void("background", "toggle")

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

      with subtest("Tab reaches the tab row, the Wi-Fi tile, the DND tile, the volume slider and the calendar's buttons in turn; Bluetooth and brightness are unavailable, and the media card has no buttons without a player"):
          wait_state(lambda found: found["active"])
          seen: list[str] = [tab_to("tabs")["focused"]]
          for _ in range(6):
              machine.send_key("tab")
              seen.append(wait_state(lambda found: found["focused"] != seen[-1])["focused"])
          assert seen == ["tabs", "wifi", "dnd", "volume", "calendarPrevious", "calendarNext", "tabs"], seen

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
          found = wait_state(lambda found: without_hover(found["tiles"]["wifi"]) == {"available": True, "on": True, "glyph": "wifi", "label": STRINGS["control.wifi.label"], "detail": connected, "opacity": 1, "radius": TILE_RADIUS, "tooltip": ""})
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
          assert ipc_prop("notifications", "dnd") == "true"
          wait_for_output(machine, "true", lambda _: bar_state()["status"]["dnd"] is True)
          history = int(ipc_prop("notifications", "historyCount"))
          machine.succeed(user_shell(shlex.join([NOTIFY_SEND, "--app-name", "Ely Test", "勿扰时的通知"])))
          wait_for_output(machine, "true", lambda _: ipc_prop("notifications", "historyCount") == str(history + 1))
          assert ipc_prop("notifications", "popupCount") == "0"
          assert layers("ely-notifications") == []
          click(on_screen(found["rects"]["dnd"]))
          wait_state(lambda found: found["tiles"]["dnd"]["on"] is False)
          assert ipc_prop("notifications", "dnd") == "false"
          park_pointer()

      with subtest("Without an adapter the Bluetooth tile stays in place, dimmed, with control.bluetooth.unavailable as its state and tool tip; without a backlight the brightness row shows control.brightness.unavailable"):
          found = state()
          unavailable = STRINGS["control.bluetooth.unavailable"]
          assert without_hover(found["tiles"]["bluetooth"]) == {"available": False, "on": False, "glyph": "bluetooth_disabled", "label": STRINGS["control.bluetooth.label"], "detail": unavailable, "opacity": DISABLED, "radius": TILE_RADIUS, "tooltip": ""}, found["tiles"]["bluetooth"]
          pointer_at(*centre(on_screen(found["rects"]["bluetooth"])))
          wait_state(lambda found: found["tiles"]["bluetooth"]["tooltip"] == unavailable)
          park_pointer()
          assert found["brightness"] == {"available": False, "percent": 0, "muted": False, "glyph": "brightness_medium", "iconOpacity": DISABLED, "valueText": STRINGS["control.brightness.unavailable"], "dragging": False, "thumb": 0, "fill": 0}, found["brightness"]

      # The test player's PlaybackStatus on the session bus.
      def playback():
          return machine.succeed(user_shell("busctl --user get-property org.mpris.MediaPlayer2.ElyTest /org/mpris/MediaPlayer2 org.mpris.MediaPlayer2.Player PlaybackStatus")).strip()

      with subtest("Without a player the media card is one line with control.media.empty; with the test player it shows its title and artist, and its play button pauses and plays the player (C5)"):
          found = open_settled()
          assert found["media"]["player"] == "" and found["wide"] is True, found["media"]
          empty = found["rects"]["mediaCard"]["height"]
          dispatch(f'hl.dsp.exec_cmd("{MPRIS_TEST}")')
          found = wait_state(lambda found: found["media"]["title"] == "Ely 测试曲" and found["settled"])
          assert found["media"]["artist"] == "Ely 乐队" and found["media"]["player"] == "Ely 测试播放器" and found["media"]["playing"] is True, found["media"]
          # The track's cover is a signed https address: it is not fetched (D24), and neither the shell's log nor the journal holds it.
          assert found["media"]["cover"] == "", found["media"]
          wait_for_output(machine, user_shell(qs_line("log", "--no-color")), lambda output: "control-center: cover of Ely 测试播放器 not shown: https is not a local file" in output)
          assert log_lines("ely-secret") == [], log_lines("ely-secret")
          assert "ely-secret" not in machine.succeed("journalctl -b --no-pager")
          assert found["rects"]["mediaCard"]["height"] > empty, (found["rects"]["mediaCard"], empty)
          assert playback() == 's "Playing"', playback()
          park_pointer()
          wait_state(lambda found: found["actions"]["card"] == 0)
          pointer_at(*centre(on_screen(found["rects"]["mediaCard"])))
          wait_state(lambda found: found["actions"]["card"] == 1)
          pointer_at(*centre(on_screen(found["rects"]["cardPlay"])))
          wait_state(lambda found: found["media"]["playTooltip"] == STRINGS["control.media.pause"])
          pointer_at(*centre(on_screen(found["rects"]["cardPrevious"])))
          elapse((TOKENS["motion"]["duration"]["tooltipDelay"] + 300) / 1000)
          assert state()["media"]["previousTooltip"] == "", state()["media"]
          click(on_screen(found["rects"]["cardPlay"]))
          wait_for_output(machine, "true", lambda _: playback() == 's "Paused"')
          wait_state(lambda found: found["media"]["playing"] is False)
          click(on_screen(found["rects"]["cardPlay"]))
          wait_for_output(machine, "true", lambda _: playback() == 's "Playing"')
          park_pointer()

      with subtest("The media page seeks the player where its slider is clicked and shows the position and length; previous and next show on intent; a drag stays on its player while another changes its state, and a track change on that player ends it"):
          found = state()
          click(on_screen(found["rects"]["media"]))
          found = wait_state(lambda found: found["tab"] == "media" and found["settled"] and found["media"]["seekAvailable"])
          park_pointer()
          wait_state(lambda found: found["actions"]["page"] == 0)
          track = on_screen(found["rects"]["seekTrack"])
          click({"x": track["x"] + track["width"] / 2 - 1, "y": track["y"], "width": 2, "height": track["height"]})
          wait_state(lambda found: found["actions"]["page"] == 1)
          wait_for_output(machine, "cat /tmp/ely-mpris-ElyTest.out", lambda output: "position 90" in output.splitlines())
          found = wait_state(lambda found: abs(found["media"]["progress"] - 50) < 2)
          assert found["media"]["position"].endswith(STRINGS["control.media.position"].replace("{position}", "").replace("{length}", "3:00")), found["media"]
          machine.screenshot("control-center-media")
          y = track["y"] + track["height"] / 2
          pointer_at(track["x"] + track["width"] * 0.25, y)
          button(True)
          wait_state(lambda found: found["media"]["seekDragging"])
          dispatch(f'hl.dsp.exec_cmd("{MPRIS_TEST} ElyTwo")')
          wait_for_output(machine, "cat /tmp/ely-mpris-ElyTwo.out", lambda output: "ready" in output.splitlines())
          machine.succeed(user_shell("busctl --user call org.mpris.MediaPlayer2.ElyTwo /org/mpris/MediaPlayer2 org.mpris.MediaPlayer2.Player Pause"))
          wait_state(lambda found: found["media"]["chosen"] == "Ely 测试播放器 ElyTwo" and found["media"]["player"] == "Ely 测试播放器" and found["media"]["seekDragging"])
          # Dragging the seek slider keeps previous and next shown even while the pointer moves below the media page (D17).
          pointer_at(track["x"] + track["width"] * 0.75, 600)
          wait_for_output(machine, "cat /tmp/ely-mpris-ElyTest.out", lambda output: "position 135" in output.splitlines())
          elapse(TOKENS["motion"]["duration"]["fast"] / 1000 + 0.15)
          assert state()["actions"]["page"] == 1, state()["actions"]
          button(False)
          wait_state(lambda found: found["media"]["player"] == "Ely 测试播放器 ElyTwo" and found["actions"]["page"] == 0)
          two = machine.succeed("cat /tmp/ely-mpris-ElyTwo.out")
          assert "position" not in two, two
          # A track change on the held player ends the drag: the slider shows the progress again and no later move seeks the new track.
          pointer_at(track["x"] + track["width"] * 0.25, y)
          button(True)
          wait_for_output(machine, "cat /tmp/ely-mpris-ElyTwo.out", lambda output: "position 45" in output.splitlines())
          machine.succeed(user_shell("busctl --user call org.mpris.MediaPlayer2.ElyTwo /org/mpris/MediaPlayer2 org.mpris.MediaPlayer2.Player Next"))
          wait_state(lambda found: found["media"]["title"] == "Ely 测试曲二" and found["media"]["seekPressed"] and not found["media"]["seekDragging"] and found["media"]["player"] == "Ely 测试播放器 ElyTwo")
          pointer_at(track["x"] + track["width"] * 0.75, y)
          pointer_at(track["x"] + track["width"] * 0.6, y)
          elapse(1)
          button(False)
          wait_state(lambda found: not found["media"]["seekPressed"])
          lines = machine.succeed("cat /tmp/ely-mpris-ElyTwo.out").splitlines()
          assert not any(line.startswith("position") for line in lines[lines.index("next") + 1:]), lines
          found = state()
          click(on_screen(found["rects"]["overview"]))
          wait_state(lambda found: found["tab"] == "overview" and found["settled"])
          machine.succeed("pkill -f ely-mpris-test")
          wait_state(lambda found: found["media"]["player"] == "")
          close_gone()
          park_pointer()

      with subtest("The calendar shows the VM's month with today marked; the buttons and Page Up / Page Down flip months and control.calendar.today brings this month back (C5)"):
          found = open_settled()
          year, month, day = machine.succeed("date '+%Y %-m %-d'").split()
          title = STRINGS["control.calendar.title"].replace("{year}", year).replace("{month}", month)
          assert found["calendar"]["title"] == title and found["calendar"]["today"] == day and found["calendar"]["days"] == 42, found["calendar"]
          assert found["actions"]["calendar"] == 0, found["actions"]
          next_month = int(month) % 12 + 1
          click(on_screen(found["rects"]["calendarNext"]))
          found = wait_state(lambda found: found["calendar"]["title"] == STRINGS["control.calendar.title"].replace("{year}", str(int(year) + (next_month == 1))).replace("{month}", str(next_month)) and found["calendar"]["today"] == "" and found["settled"])
          wait_state(lambda found: found["actions"]["calendar"] == 1)
          click(on_screen(found["rects"]["calendarToday"]))
          wait_state(lambda found: found["calendar"]["title"] == title and found["calendar"]["today"] == day)
          park_pointer()
          wait_state(lambda found: found["actions"]["calendar"] == 0)
          tab_to("calendarPrevious")
          wait_state(lambda found: found["actions"]["calendar"] == 1)
          machine.send_key("pgdn")
          wait_state(lambda found: found["calendar"]["today"] == "")
          machine.send_key("pgup")
          wait_state(lambda found: found["calendar"]["title"] == title and found["calendar"]["today"] == day)
          # The clock is read to the minute, so it may lag the VM's by one; it is read first, so the VM's is never behind it.
          shown = state()["clock"]
          hour, minute = machine.succeed("date '+%H %M'").split()
          assert len(shown[0]) == 2 and len(shown[1]) == 2 and (int(hour) * 60 + int(minute) - int(shown[0]) * 60 - int(shown[1])) % 1440 in (0, 1), (shown, hour, minute)
          close_gone()

      with subtest("The resource rings read CPU, memory and storage in 0–100 every motion.duration.resourcePoll while open; the performance page has a gauge for each and none for a battery the VM lacks (C5)"):
          found = open_settled()
          found = wait_state(lambda found: all(found["resources"][name] is not None for name in ("cpu", "memory", "storage")))
          assert all(0 <= found["resources"][name] <= 100 for name in ("cpu", "memory", "storage")) and found["resources"]["battery"] is None, found["resources"]
          first, started = found["resources"]["polls"], time.monotonic()
          elapse(3 * TOKENS["motion"]["duration"]["resourcePoll"] / 1000)
          polls, elapsed = state()["resources"]["polls"] - first, time.monotonic() - started
          expected = elapsed * 1000 / TOKENS["motion"]["duration"]["resourcePoll"]
          assert abs(polls - expected) <= 1.5, (polls, elapsed)
          click(on_screen(found["rects"]["performance"]))
          found = wait_state(lambda found: found["tab"] == "performance" and found["settled"])
          assert found["gauges"] == ["cpu", "memory", "storage"], found["gauges"]
          built, polls = found["gaugesBuilt"], found["resources"]["polls"]
          wait_state(lambda found: found["resources"]["polls"] >= polls + 2)
          found = state()
          assert found["gaugesBuilt"] == built, "a poll rebuilt the gauges"
          # Each poll reads /proc/stat afresh: a stale read compares a cpu sample with itself, which is an error.
          assert found["resources"]["cpu"] is not None and log_lines("do not advance") == [], (found["resources"], log_lines("do not advance"))
          machine.screenshot("control-center-performance")
          close_gone()
          polls = state()["resources"]["polls"]
          elapse(2 * TOKENS["motion"]["duration"]["resourcePoll"] / 1000)
          assert state()["resources"]["polls"] == polls, "the resources were read while the control center was closed"
          park_pointer()

      with subtest("After 3 notifications the notifications page shows them in their apps' groups, the group counts add up to the history's count and clear all shows on intent (C5, T12)"):
          history = int(ipc_prop("notifications", "historyCount"))
          for app, summary in [("Ely 页一", "第一条"), ("Ely 页一", "第二条"), ("Ely 页二", "第三条")]:
              machine.succeed(user_shell(shlex.join([NOTIFY_SEND, "--app-name", app, summary])))
          wait_for_output(machine, "true", lambda _: ipc_prop("notifications", "historyCount") == str(history + 3))
          # The bubbles hang under the bar's right end, over the control center's tabs, until they time out.
          wait_for_output(machine, "true", lambda _: ipc_prop("notifications", "popupCount") == "0" and layers("ely-notifications") == [])
          found = open_settled()
          click(on_screen(found["rects"]["notifications"]))
          found = wait_state(lambda found: found["tab"] == "notifications" and found["settled"] and sum(found["badges"]) == int(ipc_prop("notifications", "historyCount")))
          groups = {group["app"]: group["summaries"] for group in found["groups"]}
          assert groups["Ely 页一"] == ["第二条", "第一条"] and groups["Ely 页二"] == ["第三条"], found["groups"]
          park_pointer()
          wait_state(lambda found: found["actions"]["clearAll"] == [0])
          pages = on_screen(found["rects"]["pages"])
          pointer_at(pages["x"] + pages["width"] / 2, pages["y"] + 10)
          wait_state(lambda found: found["actions"]["clearAll"] == [1])
          machine.screenshot("control-center-notifications")
          # Two 3-row groups swap order under a still pointer without changing list height or scroll: the moved-away row hides its close button and the new top row shows its own (D17).
          ipc_void("notifications", "toggleDnd")
          wait_for_output(machine, "true", lambda _: ipc_prop("notifications", "dnd") == "true")
          for app, summary in [("Ely 页一", "第三条页一"), ("Ely 页二", "第四条"), ("Ely 页二", "第五条")]:
              machine.succeed(user_shell(shlex.join([NOTIFY_SEND, "--app-name", app, summary])))
          found = wait_state(lambda found: all(any(group["app"] == app and len(group["closes"]) == 3 for group in found["groups"]) for app in ("Ely 页二", "Ely 页一")))
          by_app = lambda found: {group["app"]: group for group in found["groups"]}
          found = wait_state(lambda found: by_app(found)["Ely 页二"]["closes"][0]["rect"]["y"] < by_app(found)["Ely 页一"]["closes"][0]["rect"]["y"])
          top_close = on_screen(by_app(found)["Ely 页二"]["closes"][0]["rect"])
          pointer_at(top_close["x"] + top_close["width"] / 2, top_close["y"] + top_close["height"] / 2)
          wait_state(lambda found: by_app(found)["Ely 页二"]["closes"][0]["opacity"] == 1 and all(close["opacity"] == 0 for close in by_app(found)["Ely 页一"]["closes"]))
          machine.succeed(user_shell(shlex.join([NOTIFY_SEND, "--app-name", "Ely 页一", "第四条页一"])))
          wait_state(lambda found: by_app(found)["Ely 页一"]["closes"][0]["rect"]["y"] < by_app(found)["Ely 页二"]["closes"][0]["rect"]["y"] and by_app(found)["Ely 页一"]["closes"][0]["opacity"] == 1 and all(close["opacity"] == 0 for close in by_app(found)["Ely 页二"]["closes"]))
          # Add a live resident group above a bottom group so merging it into Ely 页一 shrinks the history under the frozen press point during a drag.
          ipc_void("notifications", "toggleDnd")
          wait_for_output(machine, "true", lambda _: ipc_prop("notifications", "dnd") == "false")
          close_gone()
          merge_id = machine.succeed(user_shell(shlex.join(["busctl", "--user", "call", "--", "org.freedesktop.Notifications", "/org/freedesktop/Notifications", "org.freedesktop.Notifications", "Notify", "susssasa{sv}i", "Ely 临时", "0", "", "临时项", "", "2", "default", "打开", "1", "resident", "b", "true", "0"]))).split()[1]
          [bubble] = json.loads(wait_ipc(lambda output: len(json.loads(output)) == 1 and json.loads(output)[0]["settled"], "notifications", "bubbles"))
          notif_layer = layers("ely-notifications")[0]
          card = bubble["card"]
          click({"x": notif_layer["x"] + card["x"] + TOKENS["space"]["xl"], "y": notif_layer["y"] + card["y"] + card["h"] - TOKENS["space"]["md"] / 2, "width": 2, "height": 2})
          wait_for_output(machine, "true", lambda _: ipc_prop("notifications", "popupCount") == "0" and layers("ely-notifications") == [])
          ipc_void("notifications", "toggleDnd")
          wait_for_output(machine, "true", lambda _: ipc_prop("notifications", "dnd") == "true")
          found = open_settled()
          click(on_screen(found["rects"]["notifications"]))
          found = wait_state(lambda found: found["tab"] == "notifications" and found["settled"] and "Ely 临时" in by_app(found))
          # With focus on the tab bar (outside history), dragging the bottom group keeps clearAll shown even after the history shrinks past the frozen press point (D17(1), T38b).
          tab_to("tabs")
          assert state()["focused"] == "tabs", state()["focused"]
          pages = on_screen(state()["rects"]["pages"])
          bottom_close = on_screen(by_app(state())["Ely Test"]["closes"][0]["rect"])
          drag_start_x = pages["x"] + 60
          drag_start_y = bottom_close["y"] + bottom_close["height"] / 2
          drag_out_x = pages["x"] + pages["width"] + 20
          assert drag_out_x < monitor()["width"] / monitor()["scale"], (drag_out_x, monitor())
          pointer_at(drag_start_x, drag_start_y)
          wait_state(lambda found: found["actions"]["clearAll"] == [1])
          button(True)
          pointer_at(drag_start_x + 50, drag_start_y)
          wait_state(lambda found: by_app(found)["Ely Test"]["offset"] > 0)
          pointer_at(drag_start_x + 50, pages["y"] + pages["height"] + 50)
          machine.succeed(user_shell(shlex.join(["busctl", "--user", "call", "--", "org.freedesktop.Notifications", "/org/freedesktop/Notifications", "org.freedesktop.Notifications", "Notify", "susssasa{sv}i", "Ely 页一", merge_id, "", "已合并", "", "0", "0", "-1"])))
          wait_state(lambda found: "Ely 临时" not in by_app(found) and found["rects"]["pages"]["height"] < pages["height"])
          elapse(TOKENS["motion"]["duration"]["fast"] / 1000 + 0.15)
          assert state()["focused"] == "tabs" and state()["actions"]["clearAll"] == [1], state()["actions"]
          button(False)
          wait_state(lambda found: by_app(found)["Ely Test"]["offset"] == 0 and found["actions"]["clearAll"] == [0])
          # Dragging horizontally off the right edge of history keeps clearAll shown until release dismisses the group.
          top_close = on_screen(by_app(state())["Ely 页一"]["closes"][0]["rect"])
          pointer_at(drag_start_x, top_close["y"] + top_close["height"] / 2)
          wait_state(lambda found: found["actions"]["clearAll"] == [1])
          button(True)
          pointer_at(drag_out_x, top_close["y"] + top_close["height"] / 2)
          wait_state(lambda found: by_app(found)["Ely 页一"]["offset"] > 0)
          elapse(TOKENS["motion"]["duration"]["fast"] / 1000 + 0.15)
          assert state()["focused"] == "tabs" and state()["actions"]["clearAll"] == [1], state()["actions"]
          button(False)
          wait_state(lambda found: "Ely 页一" not in by_app(found) and "Ely 页二" in by_app(found) and found["actions"]["clearAll"] == [0])
          ipc_void("notifications", "toggleDnd")
          wait_for_output(machine, "true", lambda _: ipc_prop("notifications", "dnd") == "false")
          click(on_screen(found["rects"]["overview"]))
          wait_state(lambda found: found["tab"] == "overview" and found["settled"])
          close_gone()
          park_pointer()

      with subtest("Esc closes the control center"):
          open_settled()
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
          # The Pulse server, started by the first event sound, would put a dummy sink in its place (module-always-sink).
          machine.succeed(user_shell("systemctl --user stop pipewire-pulse.socket pipewire-pulse.service"))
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
