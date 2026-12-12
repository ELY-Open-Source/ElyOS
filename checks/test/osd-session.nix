# Boots ely.desktop and checks the OSD (docs/design.md section 12) and the session menu (section 13) as the session user: volume changes open the ely-osd drawer on the right frame with the new volume and it closes again, mute and more than 100%, no brightness OSD without a backlight, the last of several brightness requests read, a refresh on a volume opening and an unavailable slider after a failed read, none while the control center is open; the menu grown from the bar's session button by mouse and by its shortcuts with the keyboard, no scrim, its focus keys, its exclusion with the AI panel and the control center, a short screen, an action in flight across closing and reopening that fails, a lock that cannot start, one that never locks and one whose hyprctl hangs ignoring TERM, then lock, log out, reboot and power off from it.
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
  # Follows Hyprland's events: prints the OSD's state (through the qs given) when its layer opens, then "closed" when it closes; socat says "starting data transfer loop" on stderr once connected.
  osdWatch = pkgs.writeShellScript "ely-test-osd-watch" ''
    ${lib.getExe pkgs.socat} -d -d -u UNIX-CONNECT:"$(echo "$XDG_RUNTIME_DIR"/hypr/*/.socket2.sock)" - | while read -r line; do
      case $line in
        'openlayer>>ely-osd') "$1" ipc call -- osd state ;;
        'closelayer>>ely-osd')
          echo closed
          exit 0
          ;;
      esac
    done
  '';
  # Prints the guest's own times for the running lock confirmation (timeout around confirm-lock.sh): its start in clock ticks since boot (/proc/<pid>/stat field 22) and the ticks per second, then in seconds since boot when it ended and when no process matching $1 was left after it.
  confirmTimes = pkgs.writeShellScript "ely-test-confirm-times" ''
    set -eu
    pgrep=${lib.getExe' pkgs.procps "pgrep"}
    waitpid=${lib.getExe' pkgs.util-linux "waitpid"}
    outer=$($pgrep -f '^[^ ]*timeout --signal=KILL [0-9]+ [^ ]*confirm-lock[.]sh')
    ticks=$(${lib.getExe' pkgs.getconf "getconf"} CLK_TCK)
    read -r stat < "/proc/$outer/stat"
    read -r -a fields <<< "''${stat##*) }"
    started=''${fields[19]}
    $waitpid "$outer"
    read -r ended _ < /proc/uptime
    status=0
    left=$($pgrep -f "$1") || status=$?
    if [ "$status" -eq 0 ]; then
      $waitpid --exited $left
    elif [ "$status" -ne 1 ]; then
      exit "$status"
    fi
    read -r cleared _ < /proc/uptime
    echo "$started $ticks $ended $cleared"
  '';
in
if pkgs.stdenv.hostPlatform.isLinux then
  pkgs.testers.runNixOSTest {
    name = "osd-session";
    nodes.machine =
      { config, ... }:
      {
        # Comes before the system's hyprctl in the session's PATH: while HYPRCTL_HANGS exists it hangs ignoring TERM under a name of its own.
        users.users.alice.packages = [
          (pkgs.writeShellScriptBin "hyprctl" ''
            if [ -e /tmp/ely-test-hyprctl-hangs ]; then
              exec ${pkgs.writeShellScript "ely-test-hyprctl-hang" ''
                trap "" TERM
                while :; do
                  ${lib.getExe' pkgs.coreutils "sleep"} 86399
                done
              ''}
            fi
            exec ${lib.getExe' config.programs.hyprland.package "hyprctl"} "$@"
          '')
        ];
        imports = [
          desktop.node
          desktop.promptNode
        ];
        # The VM has no sound card; a null sink gives the shell a default sink.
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
      };
    extraPythonPackages = python: [ python.pillow ];
    testScript = ''
      import datetime
      import re
      import time
      from typing import Any
      from PIL import Image

      ${desktop.pythonHelpers}
      ${desktop.ipcHelpers (lib.getExe' pkgs.quickshell "qs")}
      ${desktop.agreetyHelpers}

      TOKENS = json.load(open("${../../design/tokens.json}"))
      STRINGS = json.load(open("${../../shell/strings/zh_CN.json}"))
      WPCTL = "${lib.getExe' pkgs.wireplumber "wpctl"}"
      SLEEP = "${lib.getExe' pkgs.coreutils "sleep"}"
      FLOCK = "${lib.getExe' pkgs.util-linux "flock"}"
      OSD_WATCH = "${osdWatch}"
      HYPRCTL_HANGS = "/tmp/ely-test-hyprctl-hangs"
      # Processes a lock confirmation starts: confirm-lock.sh, timeout around it or a query, and the hanging hyprctl stand-in with its sleep; brackets keep pgrep's own shell out, and the driver's own timeout runs bash first.
      CONFIRM_PROCESSES = "confirm-lock[.]sh|^timeout --(signal|kill-after)|ely-test-hyprctl-han[g]|sleep 8639[9]"
      # The session menu's deadline for a lock confirmation and one query's time limit within it (Session.qml).
      LOCK_CONFIRM_SECONDS = 15
      LOCK_QUERY_SECONDS = 2
      # What the guest may take beyond a limit to start timeout and deliver its SIGKILL, measured on the guest's clock.
      LATENCY = 1
      CONFIRM_TIMES = "${confirmTimes}"
      TIMES = "/tmp/ely-test-confirm-times"
      DEADLINE = f"session: lock failed: .* reached its deadline of {LOCK_CONFIRM_SECONDS} s"
      BACKLIGHT = "/sys/class/backlight/ely-test"
      FRAME = TOKENS["size"]["frame"]["thickness"]
      RESERVED = [FRAME, TOKENS["size"]["bar"]["height"], FRAME, FRAME]
      NO_BACKLIGHT = "osd: no backlight device, the brightness OSD stays hidden"
      # A face switch away from the session menu as the journal shows it.
      SWITCH = "bar: popout growing from session|session: view|session: closing"

      def fill(key, **values):
          text = STRINGS[key]
          for name, value in values.items():
              text = text.replace("{" + name + "}", str(value))
          return text

      def monitor():
          monitors = json.loads(machine.succeed(user_shell("hyprctl -i 0 -j monitors")))
          assert len(monitors) == 1, monitors
          return monitors[0]

      def layers(namespace):
          found = json.loads(machine.succeed(user_shell("hyprctl -i 0 -j layers")))
          return [layer for screen in found.values() for level in screen["levels"].values() for layer in level if layer["namespace"] == namespace]

      def wait_osd(predicate):
          state = json.loads(wait_ipc(lambda output: predicate(json.loads(output)), "osd", "state"))
          machine.log(f"osd: {json.dumps(state, ensure_ascii=False)}")
          return state

      def wait_session(predicate):
          state = json.loads(wait_ipc(lambda output: predicate(json.loads(output)), "session", "state"))
          machine.log(f"session: {json.dumps(state, ensure_ascii=False)}")
          return state

      def wait_bar(predicate):
          return json.loads(wait_ipc(lambda output: predicate(json.loads(output)[0]), "bar", "state"))[0]

      def volume(*args):
          machine.succeed(user_shell(shlex.join([WPCTL, *args])))

      def shell_journal(pattern):
          """The shell's journal lines matching pattern, each with the guest's monotonic time in ms; journalctl gives a line with colour codes as a list of bytes."""
          _, output = machine.execute(f"journalctl -b -t ely-shell -o json -g {shlex.quote(pattern)}")
          entries = [json.loads(line) for line in output.splitlines()]
          return [(int(entry["__MONOTONIC_TIMESTAMP"]) / 1000, entry["MESSAGE"] if isinstance(entry["MESSAGE"], str) else bytes(entry["MESSAGE"]).decode()) for entry in entries]

      def set_scale(scale):
          lua = f'hl.monitor({{ output = "{monitor()["name"]}", mode = "preferred", position = "auto", scale = {scale} }})'
          machine.succeed(user_shell(f"hyprctl -i 0 eval {shlex.quote(lua)}"))
          wait_json("hyprctl -i 0 -j monitors", lambda monitors: monitors[0]["scale"] == scale)

      def reserved_unchanged():
          assert monitor()["reserved"] == RESERVED, monitor()["reserved"]

      # A real pointer: the VM's USB tablet, driven through QMP with absolute coordinates (0–0x7fff across the screen).
      # QMPSession.send declares its arguments as dict[str, str], but input-send-event takes a list of events.
      def send_events(events):
          qmp = machine.qmp_client
          assert qmp is not None
          arguments: Any = {"events": events}
          qmp.send("input-send-event", arguments)

      def point_at(rect):
          screen = monitor()
          x = (rect["x"] + rect["width"] / 2) * screen["scale"]
          y = (rect["y"] + rect["height"] / 2) * screen["scale"]
          send_events([{"type": "abs", "data": {"axis": axis, "value": round(position / size * 0x7FFF)}} for axis, position, size in [("x", x, screen["width"]), ("y", y, screen["height"])]])

      def click(rect):
          point_at(rect)
          for down in [True, False]:
              send_events([{"type": "btn", "data": {"down": down, "button": "left"}}])

      def screenshot(name):
          path = os.path.join(os.environ["TMPDIR"], f"{name}.png")
          machine.screenshot(path)
          return Image.open(path).convert("RGB")

      def ready(state):
          return state["shown"] and state["settled"] and state["windowActive"]

      def button(state, name):
          return next(item for item in state["buttons"] if item["name"] == name)

      def open_menu():
          """Open the menu with its shortcut and wait until it has the keyboard, the focus on lock."""
          machine.send_key("meta_l-esc")
          return wait_session(lambda state: ready(state) and state["focused"] == "lock")

      def closed(state):
          return not state["shown"] and not state["visible"]

      def inside(rect, face):
          return face["x"] <= rect["x"] and rect["x"] + rect["width"] <= face["x"] + face["width"] and face["y"] <= rect["y"] and rect["y"] + rect["height"] <= face["y"] + face["height"]

      def session_face():
          return wait_bar(lambda state: state["popout"]["item"] == "session" and state["popout"]["shown"])["popout"]["rect"]

      def ai_state():
          return json.loads(ipc("ai-panel", "state"))

      def control_state():
          return json.loads(ipc("control-center", "state"))

      def start_confirm_times():
          machine.succeed(f"rm -f {TIMES} && systemd-run --collect --unit=ely-test-confirm-times --property=StandardOutput=file:{TIMES} --property=StandardError=file:{TIMES} {CONFIRM_TIMES} '{CONFIRM_PROCESSES}'")

      def assert_deadline_failure(number, what):
          """Assert on the guest's clock that the lock confirmation ended at its deadline, that the shell's number-th deadline failure reached the journal no earlier than that deadline and less than LATENCY after it, and that nothing the confirmation started outlived one query's limit after it.

          /proc/<pid>/stat's start, /proc/uptime and the journal's __MONOTONIC_TIMESTAMP (taken when journald receives the line on the main shell's stream socket) all count from boot; a VM that never suspends keeps CLOCK_BOOTTIME and CLOCK_MONOTONIC equal.
          """
          ticks, per_second, ended, cleared = map(float, wait_for_output(machine, f"cat {TIMES}", lambda output: len(output.split()) == 4).split())
          started = ticks / per_second
          entries = wait_for_output(machine, f"journalctl -b -t ely-shell -o json -g {shlex.quote(DEADLINE)}", lambda output: len(output.splitlines()) >= number).splitlines()
          logged = int(json.loads(entries[number - 1])["__MONOTONIC_TIMESTAMP"]) / 1e6
          machine.log(f"{what}: the confirmation ended {ended - started:.2f} s after it started, the menu's failure was logged {logged - started:.2f} s after, nothing of it left {cleared - started:.2f} s after")
          assert LOCK_CONFIRM_SECONDS <= ended - started < LOCK_CONFIRM_SECONDS + LATENCY, (started, ended)
          # ended is read once waitpid wakes, after the exit, so the log's lower bound is the deadline timeout kills at.
          assert LOCK_CONFIRM_SECONDS <= logged - started < LOCK_CONFIRM_SECONDS + LATENCY, (started, ended, logged)
          assert cleared - started < LOCK_CONFIRM_SECONDS + LOCK_QUERY_SECONDS + LATENCY, (started, cleared)

      def boot_id():
          return machine.succeed("cat /proc/sys/kernel/random/boot_id").strip()

      machine.start(allow_reboot=True)
      wait_for_shell(machine)
      machine.wait_until_succeeds(user_shell(f"{WPCTL} inspect @DEFAULT_AUDIO_SINK@"), timeout=60)
      wait_bar(lambda state: state["status"]["volume"]["ready"])
      volume("set-mute", "@DEFAULT_AUDIO_SINK@", "0")

      with subtest("A volume change opens the ely-osd layer showing the new volume, then closes it (O1)"):
          entrances = wait_osd(closed)["entrances"]
          machine.succeed(user_shell(f"nohup {OSD_WATCH} {QS} > $XDG_RUNTIME_DIR/osd-watch.out 2> $XDG_RUNTIME_DIR/osd-watch.err &"))
          wait_for_output(machine, user_shell("cat $XDG_RUNTIME_DIR/osd-watch.err"), lambda output: "starting data transfer loop" in output)
          volume("set-volume", "@DEFAULT_AUDIO_SINK@", "0.3")
          events = wait_for_output(machine, user_shell("cat $XDG_RUNTIME_DIR/osd-watch.out"), lambda output: output.endswith("closed\n")).splitlines()
          machine.execute("pkill -x socat")
          # Read while the layer was open, so while it showed.
          [shown, last] = events
          state = json.loads(shown)
          machine.log(f"osd while open: {shown}")
          assert last == "closed" and state["shown"] and state["visible"], events
          assert (state["entrances"], state["volume"]["glyph"], state["volume"]["label"], state["volume"]["fill"]) == (entrances + 1, "volume_down", fill("osd.volume.label", percent=30), 0.3), state
          state = wait_osd(closed)
          assert state["entrances"] == entrances + 1, state
          assert layers("ely-osd") == [], layers("ely-osd")

      with subtest("A second change while shown updates the open drawer without opening it again and restarts the hold, which ends motion.duration.osdHold (±1 frame) after the last change (O2, O3); more than 100% reads as it is with the fill full, mute reads osd.volume.muted"):
          entrances = wait_osd(closed)["entrances"]
          changes, closes = len(shell_journal("osd: volume changed")), len(shell_journal("osd: hold over"))
          volume("set-volume", "@DEFAULT_AUDIO_SINK@", "0.6")
          # Shown, not settled: a poll that saw it settled may come at the end of the hold.
          wait_osd(lambda state: state["shown"] and state["volume"]["label"] == fill("osd.volume.label", percent=60))
          volume("set-volume", "@DEFAULT_AUDIO_SINK@", "1.2")
          state = wait_osd(lambda state: state["settled"] and state["volume"]["label"] == fill("osd.volume.label", percent=120))
          # Opened once: the second change did not draw the drawer again.
          assert (state["entrances"], state["volume"]["glyph"], state["volume"]["fill"], state["volume"]["fillColor"]) == (entrances + 1, "volume_up", 1, TOKENS["color"]["focus"]), state
          state = wait_osd(closed)
          assert state["entrances"] == entrances + 1, state
          received = shell_journal("osd: volume changed")[changes:]
          [(closed_at, _)] = shell_journal("osd: hold over")[closes:]
          assert len(received) >= 2 and "opening" in received[0][1] and all("holding" in message for _, message in received[1:]), received
          hold, frame = TOKENS["motion"]["duration"]["osdHold"], 1000 / monitor()["refreshRate"]
          machine.log(f"the drawer closed {closed_at - received[-1][0]:.1f} ms after the last change and {closed_at - received[0][0]:.1f} ms after the first, a frame is {frame:.1f} ms")
          assert abs(closed_at - received[-1][0] - hold) <= frame, (received, closed_at, frame)
          assert closed_at - received[0][0] > hold + frame, (received, closed_at)
          volume("set-mute", "@DEFAULT_AUDIO_SINK@", "1")
          state = wait_osd(lambda state: closed(state) and state["entrances"] == entrances + 2)
          assert (state["volume"]["glyph"], state["volume"]["label"], state["volume"]["fillColor"]) == ("volume_off", STRINGS["osd.volume.muted"], TOKENS["color"]["fgDisabled"]), state
          volume("set-mute", "@DEFAULT_AUDIO_SINK@", "0")
          wait_osd(lambda state: closed(state) and state["entrances"] == entrances + 3)

      with subtest("While shown the drawer sits at the middle of the right frame with the volume slider over the unavailable brightness one, and reserves nothing (O1, screenshot)"):
          # Volume changes without pause keep the drawer open for the checks and the screenshot.
          machine.succeed(user_shell(f"nohup sh -c 'while :; do {WPCTL} set-volume @DEFAULT_AUDIO_SINK@ 0.62; {WPCTL} set-volume @DEFAULT_AUDIO_SINK@ 0.63; done' > /dev/null 2>&1 &"))
          state = wait_osd(lambda state: state["settled"])
          [layer] = layers("ely-osd")
          screen = monitor()
          drawer = state["drawer"]
          width, height = screen["width"] / screen["scale"], screen["height"] / screen["scale"]
          assert layer["x"] + drawer["x"] + drawer["width"] == width, (layer, drawer, screen)
          assert abs(layer["y"] + drawer["y"] + drawer["height"] / 2 - height / 2) <= 1, (layer, drawer, screen)
          volume_slider, brightness_slider = state["volume"], state["brightness"]
          size = TOKENS["size"]["osd"]
          assert all((item["width"], item["height"]) == (size["width"], size["height"]) for item in [volume_slider, brightness_slider]), state
          assert volume_slider["x"] == brightness_slider["x"] and brightness_slider["y"] - volume_slider["y"] == size["height"] + TOKENS["space"]["md"], state
          assert drawer["x"] <= volume_slider["x"] and volume_slider["x"] + size["width"] <= drawer["x"] + drawer["width"] - FRAME, state
          assert volume_slider["fill"] in [0.62, 0.63] and volume_slider["available"] and not brightness_slider["available"], state
          assert state["exclusiveZone"] == 0, state
          reserved_unchanged()
          machine.screenshot("osd")
          after = wait_osd(lambda state: True)
          assert after["settled"] and after["entrances"] == state["entrances"], (state, after)
          machine.succeed("pkill -f 'while :; do .*wpctl'")
          wait_osd(closed)
          assert layers("ely-osd") == [], layers("ely-osd")

      with subtest("Without a backlight osd showBrightness shows nothing and logs that once"):
          machine.fail("ls /sys/class/backlight/*")
          before = wait_osd(closed)
          ipc_void("osd", "showBrightness")
          wait_osd(lambda state: state["brightnessChecks"] == before["brightnessChecks"] + 1)
          ipc_void("osd", "showBrightness")
          state = wait_osd(lambda state: state["brightnessChecks"] == before["brightnessChecks"] + 2)
          assert closed(state) and not state["brightness"]["available"] and state["entrances"] == before["entrances"], state
          shell_log = machine.succeed(user_shell(qs_line("log", "--no-color")))
          assert shell_log.count(NO_BACKLIGHT) == 1, shell_log.count(NO_BACKLIGHT)

      with subtest("osd showBrightness during a backlight read reads it again once that read ends, and shows the later value"):
          # A stand-in backlight whose brightness is a FIFO: each read waits until the test writes a value.
          machine.succeed(f"mount -t tmpfs ely-test-backlight /sys/class/backlight && mkdir {BACKLIGHT} && echo 100 > {BACKLIGHT}/max_brightness && mkfifo -m 644 {BACKLIGHT}/brightness")
          before = wait_osd(closed)
          ipc_void("osd", "showBrightness")
          state = json.loads(ipc("osd", "state"))
          assert state["brightnessReading"] and state["brightnessChecks"] == before["brightnessChecks"], state
          ipc_void("osd", "showBrightness")
          machine.succeed(f"timeout 30 sh -c 'echo 40 > {BACKLIGHT}/brightness'")
          state = wait_osd(lambda state: state["brightnessChecks"] == before["brightnessChecks"] + 1)
          assert state["brightnessReading"] and state["brightness"]["available"] and state["brightness"]["fill"] == 0.4, state
          # Waits for the second read to open the FIFO.
          machine.succeed(f"timeout 30 sh -c 'echo 70 > {BACKLIGHT}/brightness'")
          state = wait_osd(lambda state: state["brightnessChecks"] == before["brightnessChecks"] + 2)
          assert not state["brightnessReading"] and (state["brightness"]["glyph"], state["brightness"]["fill"], state["brightness"]["label"], state["entrances"]) == ("brightness_medium", 0.7, fill("osd.brightness.label", percent=70), before["entrances"] + 1), state
          wait_osd(closed)

      with subtest("A volume change that opens the drawer reads the backlight again without opening it for brightness; a failed read leaves the brightness unavailable without the old percentage"):
          machine.succeed(f"rm {BACKLIGHT}/brightness && echo 55 > {BACKLIGHT}/brightness")
          before = wait_osd(closed)
          shown_for_brightness = len(shell_journal("osd: brightness changed"))
          volume("set-volume", "@DEFAULT_AUDIO_SINK@", "0.45")
          state = wait_osd(lambda state: state["brightnessChecks"] == before["brightnessChecks"] + 1 and not state["brightnessReading"])
          assert state["entrances"] == before["entrances"] + 1 and (state["brightness"]["available"], state["brightness"]["fill"], state["brightness"]["label"]) == (True, 0.55, fill("osd.brightness.label", percent=55)), state
          wait_osd(closed)
          machine.succeed(f"echo x > {BACKLIGHT}/brightness")
          volume("set-volume", "@DEFAULT_AUDIO_SINK@", "0.35")
          state = wait_osd(lambda state: state["brightnessChecks"] == before["brightnessChecks"] + 2 and not state["brightnessReading"])
          assert state["entrances"] == before["entrances"] + 2 and (state["brightness"]["available"], state["brightness"]["fill"], state["brightness"]["label"]) == (False, 0, STRINGS["osd.brightness.unavailable"]), state
          assert len(shell_journal("osd: cannot read the backlight: exit 0")) == 1
          assert len(shell_journal("osd: brightness changed")) == shown_for_brightness
          wait_osd(closed)
          machine.succeed("umount /sys/class/backlight")

      with subtest("With the control center open a volume change shows no OSD"):
          entrances = wait_osd(closed)["entrances"]
          ipc_void("control-center", "open")
          volume("set-volume", "@DEFAULT_AUDIO_SINK@", "0.5")
          # The bar reads the same sink in the same process, so once it shows 50 the OSD has seen the change too.
          wait_bar(lambda state: state["status"]["volume"]["percent"] == 50)
          state = json.loads(ipc("osd", "state"))
          assert closed(state) and state["entrances"] == entrances, state
          ipc_void("control-center", "close")

      with subtest("The bar's session button grows the menu from itself, four buttons in a column with the keyboard and lock focused, no scrim (S1)"):
          wait_session(closed)
          bar = wait_bar(lambda state: True)
          screen = monitor()
          # A desktop point away from the menu, in physical pixels, with the wallpaper's drift paused.
          spot = (round(100 * screen["scale"]), round(400 * screen["scale"]))
          ipc_void("background", "toggle")
          bare = screenshot("session-bare").getpixel(spot)
          click(bar["rects"]["session"])
          state = wait_session(lambda state: ready(state) and state["focused"] == "lock")
          assert state["error"] == "" and state["errorRect"] is None, state
          assert [(item["name"], item["label"], item["glyph"]) for item in state["buttons"]] == [("lock", STRINGS["session.lock"], "lock"), ("logout", STRINGS["session.logout"], "logout"), ("poweroff", STRINGS["session.poweroff"], "power_settings_new"), ("reboot", STRINGS["session.reboot"], "restart_alt")], state["buttons"]
          size = TOKENS["size"]["session"]["button"]
          rects = [item["rect"] for item in state["buttons"]]
          assert all(rect["width"] == size and rect["height"] == size and rect["x"] == rects[0]["x"] for rect in rects), rects
          assert all(rects[i + 1]["y"] - rects[i]["y"] == size + TOKENS["space"]["lg"] for i in range(3)), rects
          popout = wait_bar(lambda state: state["popout"]["item"] == "session")["popout"]
          face = popout["rect"]
          # Centred under the button, or kept clear of the frame's corner at the screen's right edge (docs/design.md section 7).
          button_centre = bar["rects"]["session"]["x"] + bar["rects"]["session"]["width"] / 2
          right_bound = round(screen["width"] / screen["scale"] - FRAME - 2 * TOKENS["radius"]["frame"])
          assert abs(face["x"] + face["width"] - min(button_centre + face["width"] / 2, right_bound)) <= 1 and face["y"] == TOKENS["size"]["bar"]["height"], (face, bar["rects"]["session"], right_bound)
          assert all(face["x"] <= rect["x"] and rect["x"] + size <= face["x"] + face["width"] and rect["y"] + size <= face["y"] + face["height"] for rect in rects), (face, rects)
          assert len(layers("ely-bar-popout")) == 1 and layers("ely-session") == [], layers("ely-bar-popout")
          assert screenshot("session-open").getpixel(spot) == bare, spot
          ipc_void("background", "toggle")
          reserved_unchanged()

      with subtest("Letters with a modifier do nothing; Up, Down and Tab move the focus background; Esc closes the menu and its face"):
          # Handled before the arrow after them, so once that moved the focus they have been ignored.
          for key in ["ctrl-r", "ctrl-p", "ctrl-o", "ctrl-l", "alt-r", "shift-p"]:
              machine.send_key(key)
          for key, name in [("down", "logout"), ("tab", "poweroff"), ("shift-tab", "logout"), ("up", "lock"), ("up", "reboot")]:
              machine.send_key(key)
              state = wait_session(lambda state: state["focused"] == name and state["focus"] == button(state, name)["rect"])
          assert state["busy"] == "" and ready(state), state
          machine.send_key("esc")
          # The pointer goes through from the moment the face starts closing.
          popout = wait_bar(lambda state: not state["popout"]["shown"])["popout"]
          assert popout["input"]["height"] == 0, popout
          wait_session(closed)
          wait_bar(lambda state: state["popout"]["item"] == "")
          assert layers("ely-bar-popout") == [], layers("ely-bar-popout")

      with subtest("CTRL+ALT+Delete opens the menu, and clicking outside the buttons closes it"):
          machine.send_key("ctrl-alt-delete")
          state = wait_session(lambda state: ready(state) and state["focused"] == "lock")
          click({"x": 0, "y": monitor()["height"] / monitor()["scale"] - 1, "width": 0, "height": 0})
          wait_session(closed)

      with subtest("A click on another bar item closes the menu at once: its keys stop and Esc closes the new face"):
          bar = wait_bar(lambda state: True)
          click(bar["rects"]["session"])
          wait_session(lambda state: ready(state) and state["focused"] == "lock")
          click(bar["rects"]["weather"])
          wait_bar(lambda state: state["popout"]["item"] == "weather" and state["popout"]["shown"])
          state = wait_session(lambda state: not state["shown"])
          assert not state["windowActive"], state
          machine.send_key("down")
          machine.send_key("esc")
          wait_bar(lambda state: state["popout"]["item"] == "")
          state = wait_session(closed)
          assert state["focused"] == "lock" and state["busy"] == "", state

      with subtest("Switching the face to the AI panel or the control center at once takes the menu's keys away, and back: each closes the other and the keys go to the face shown"):
          bar = wait_bar(lambda state: True)
          for target, face, opened in [("ai-panel", "chat", lambda: ai_state()["aiPanelOpen"]), ("control-center", "control", lambda: control_state()["open"])]:
              open_menu()
              seen = len(shell_journal(SWITCH))
              ipc_void(target, "open")
              wait_bar(lambda state: state["popout"]["item"] == face and state["popout"]["shown"])
              state = wait_session(lambda state: not state["shown"])
              assert opened() and state["busy"] == "" and not state["takesKeys"], (target, state)
              # The view stopped taking keys (a disabled item gets no key events) as the face switched, before the menu's asynchronous close.
              lines = [message for _, message in shell_journal(SWITCH)[seen:]]
              machine.log(f"{target}: {lines}")
              order = [next(i for i, line in enumerate(lines) if part in line) for part in [f"growing from session into {face}", "session: view stops taking keys", "session: closing"]]
              assert order == sorted(order), lines
              click(bar["rects"]["session"])
              state = wait_session(lambda state: ready(state) and state["focused"] == "lock")
              assert state["takesKeys"] and not opened(), (target, state)
              machine.send_key("down")
              wait_session(lambda state: state["focused"] == "logout")
              machine.send_key("esc")
              wait_session(closed)
              wait_bar(lambda state: state["popout"]["item"] == "")

      with subtest("On a screen 400 logical pixels high the column scrolls in the face, the focused button scrolls into view, a failure's card shows whole at the face's top, and reopening after the wheel shows lock"):
          set_scale(2)
          # Another user's block on shutdowns makes reboot fail at once.
          machine.succeed(f"systemd-run --collect --unit=ely-test-inhibit-short systemd-inhibit --what=shutdown --mode=block --who=ely-test --why=test {SLEEP} infinity")
          machine.wait_until_succeeds("systemd-inhibit --list --no-legend | grep -q ely-test", timeout=30)
          open_menu()
          machine.send_key("up")
          state = wait_session(lambda state: state["focused"] == "reboot" and state["focus"] == button(state, "reboot")["rect"] and state["settled"])
          face = session_face()
          rect = button(state, "reboot")["rect"]
          assert face["height"] < 4 * TOKENS["size"]["session"]["button"] and inside(rect, face), (face, rect)
          machine.send_key("ret")
          state = wait_session(lambda state: state["error"] and state["settled"])
          face = session_face()
          assert state["errorText"] == state["error"] and state["errorRect"]["height"] > 0 and inside(state["errorRect"], face) and state["errorRect"]["y"] == face["y"] + TOKENS["space"]["lg"], (state, face)
          assert inside(button(state, "reboot")["rect"], face), (state, face)
          machine.succeed("systemctl stop ely-test-inhibit-short")
          wait_session(lambda state: state["error"] == "")
          machine.send_key("esc")
          wait_session(closed)
          state = open_menu()
          face = session_face()
          point_at(face)
          # Wheel notches down (QEMU's mouse_move dz < 0) until lock has left the face.
          for _ in range(10):
              machine.send_monitor_command("mouse_move 0 0 -1")
          state = wait_session(lambda state: not inside(button(state, "lock")["rect"], face))
          assert state["focused"] == "lock", state
          machine.send_key("esc")
          wait_session(closed)
          state = open_menu()
          face = session_face()
          assert inside(button(state, "lock")["rect"], face) and state["focus"] == button(state, "lock")["rect"], (state, face)
          machine.send_key("esc")
          wait_session(closed)
          set_scale(1)

      with subtest("Screenshot of the session menu"):
          open_menu()
          machine.screenshot("session-menu")
          machine.send_key("esc")
          wait_session(closed)

      with subtest("An action in flight stays across closing and reopening, other actions wait for it, and its failure shows session.error.action_failed with its error in a card beside the buttons until motion.duration.errorHold has passed (S2)"):
          # Another user's block on shutdowns, which the session user may not override.
          machine.succeed(f"systemd-run --unit=ely-test-inhibit systemd-inhibit --what=shutdown --mode=block --who=ely-test --why=test {SLEEP} infinity")
          machine.wait_until_succeeds("systemd-inhibit --list --no-legend | grep -q ely-test", timeout=30)
          # logind asks polkit whether the user may override the block: stopped, polkit holds systemctl reboot until it continues.
          machine.succeed("systemctl kill --signal=SIGSTOP polkit.service")
          open_menu()
          machine.send_key("r")
          wait_session(lambda state: state["busy"] == "reboot")
          machine.send_key("esc")
          wait_session(closed)
          state = open_menu()
          assert state["busy"] == "reboot" and [item["waiting"] for item in state["buttons"]] == [False, False, False, True], state
          # P is ignored while reboot is in flight: once the Esc after it has closed the menu, reboot is still the action in flight.
          machine.send_key("p")
          machine.send_key("esc")
          wait_session(closed)
          state = open_menu()
          assert state["busy"] == "reboot" and not state["error"], state
          machine.succeed("systemctl kill --signal=SIGCONT polkit.service")
          failed = fill("session.error.action_failed", action=STRINGS["session.reboot"], detail="")
          state = wait_session(lambda state: state["error"] and state["settled"])
          # The detail is systemctl's stderr, which the failure's log line carries on and after it.
          shell_log = machine.succeed("journalctl -b -t ely-shell -o cat").splitlines()
          # The short screen's subtest failed a reboot before this one.
          at = [i for i, line in enumerate(shell_log) if "session: reboot failed: " in line][-1]
          lines = state["error"][len(failed):].splitlines()
          logged = [re.sub(r"^.*session: reboot failed: systemctl reboot exited with \d+ \(\d+\): ", "", shell_log[at]), *shell_log[at + 1 : at + len(lines)]]
          assert state["busy"] == "" and state["error"].startswith(failed) and lines and lines == logged, (state, logged)
          assert state["errorText"] == state["error"] and state["errorRect"]["height"] > 0, state
          assert all(not item["waiting"] for item in state["buttons"]), state
          card, first = state["errorRect"], state["buttons"][0]["rect"]
          assert card["x"] + card["width"] + TOKENS["space"]["lg"] == first["x"] and card["y"] == first["y"], (card, first)
          machine.succeed("systemctl stop ely-test-inhibit")
          wait_session(lambda state: state["error"] == "" and state["errorRect"] is None)
          # On the guest's clock from the failure to the hold's end; Qt may run a timer this long 5% off.
          failed_at = shell_journal("session: reboot failed: ")[-1][0]
          cleared_at = shell_journal("session: error hold over")[-1][0]
          error_hold = TOKENS["motion"]["duration"]["errorHold"]
          machine.log(f"the error card left {cleared_at - failed_at:.0f} ms after the failure")
          assert abs(cleared_at - failed_at - error_hold) <= error_hold / 20, (failed_at, cleared_at)
          machine.send_key("esc")
          wait_session(closed)

      with subtest("Lock fails with session.error.action_failed and the check's reason when the lock screen cannot start, and the menu stays"):
          [signature] = machine.succeed(user_shell("ls $XDG_RUNTIME_DIR/hypr")).split()
          # Holding the instance's lock file makes the lock screen's unit fail at once, under a name that is no lock unit's.
          holder = f"{FLOCK} $XDG_RUNTIME_DIR/ely-lock-{signature}.lock {SLEEP} infinity"
          machine.succeed(user_shell(f"systemd-run --user --unit=ely-test-lock-holder {holder}"))
          open_menu()
          machine.send_key("l")
          state = wait_session(lambda state: state["error"] and state["settled"])
          reason = f"no lock screen unit ely-lock-{signature}-*.service is active or activating and the session is not locked"
          assert ready(state) and state["busy"] == "" and state["error"] == fill("session.error.action_failed", action=STRINGS["session.lock"], detail=reason), state
          assert machine.succeed(user_shell("hyprctl -i 0 locked")) == "false\n"
          machine.succeed(user_shell("systemctl --user stop ely-test-lock-holder"))
          machine.send_key("esc")
          wait_session(closed)

      with subtest("Lock fails with session.error.action_failed at its deadline when the lock screen unit runs but the session never locks, and the other actions work again"):
          # A stand-in named as a lock unit of this instance only sleeps, holding the lock file: the lock screen's own unit fails at once, and nothing locks.
          unit = f"ely-lock-{signature}-stand-in.service"
          machine.succeed(user_shell(f"systemd-run --user --unit={unit} {holder}"))
          open_menu()
          machine.send_key("l")
          wait_session(lambda state: state["busy"] == "lock")
          machine.wait_until_succeeds("pgrep -f confirm-lock[.]sh")
          start_confirm_times()
          state = wait_session(lambda state: state["error"] and state["settled"])
          assert ready(state) and state["busy"] == "" and state["error"] == fill("session.error.action_failed", action=STRINGS["session.lock"], detail=""), state
          assert all(not item["waiting"] for item in state["buttons"]), state
          assert_deadline_failure(1, "the unit that never locks")
          assert machine.succeed(user_shell(f"systemctl --user is-active {unit}")) == "active\n"
          assert machine.succeed(user_shell("hyprctl -i 0 locked")) == "false\n"
          machine.succeed(user_shell(f"systemctl --user stop {unit}"))
          # Keys move the focus again, which they do only with no action in flight.
          machine.send_key("down")
          wait_session(lambda state: state["focused"] == "logout" and state["busy"] == "")
          machine.send_key("esc")
          wait_session(closed)

      with subtest("Lock fails at its deadline when hyprctl hangs ignoring TERM, and nothing the confirmation started outlives the deadline and one query's limit, on two retries too"):
          machine.succeed(user_shell(f"systemd-run --user --unit={unit} {holder}"))
          machine.succeed(f"touch {HYPRCTL_HANGS}")
          open_menu()
          for attempt in range(3):
              pressed = time.monotonic()
              machine.send_key("l")
              wait_session(lambda state: state["busy"] == "lock")
              machine.wait_until_succeeds("pgrep -f ely-test-hyprctl-han[g]")
              start_confirm_times()
              state = wait_session(lambda state: state["busy"] == "" and state["error"] and state["settled"])
              assert ready(state) and state["error"] == fill("session.error.action_failed", action=STRINGS["session.lock"], detail=""), state
              # The error shows at the deadline; a query started before it lives at most its own limit after it, and the driver retries once a second.
              machine.wait_until_fails(f"pgrep -fa '{CONFIRM_PROCESSES}'", timeout=datetime.timedelta(seconds=LOCK_QUERY_SECONDS + 1))
              machine.log(f"attempt {attempt}: nothing left {time.monotonic() - pressed:.1f} s after L")
              # The subtest before this one logged the first deadline failure.
              assert_deadline_failure(attempt + 2, f"attempt {attempt}")
          # Quickshell reports the deadline as a crash with code 9, for this subtest's three tries and the earlier one whose unit only ran.
          shell_log = machine.succeed(user_shell(qs_line("log", "--no-color")))
          assert shell_log.count(f"reached its deadline of {LOCK_CONFIRM_SECONDS} s") == 4, shell_log
          machine.succeed(f"rm {HYPRCTL_HANGS}")
          machine.succeed(user_shell(f"systemctl --user stop {unit}"))
          machine.send_key("esc")
          wait_session(closed)

      with subtest("Lock in the menu locks the session through the lock screen and closes the menu"):
          state = open_menu()
          click(button(state, "lock")["rect"])
          wait_session(lambda state: not state["shown"])
          # The menu stays open until Hyprland reports the session locked (S1).
          assert machine.succeed(user_shell("hyprctl -i 0 locked")) == "true\n"
          wait_session(closed)
          # The lock screen's own state, once its card has the keyboard.
          wait_for_output(machine, user_shell("env -u QS_CONFIG_PATH " + qs_line("ipc", "-p", "/etc/ely/lock", "call", "--", "lock", "state")), lambda output: output.startswith("{") and json.loads(output)["card"]["windowActive"] and json.loads(output)["card"]["focused"])
          machine.send_chars(PASSWORD + "\n")
          wait_for_output(machine, user_shell("hyprctl -i 0 locked"), lambda output: output == "false\n")

      assert_shell_kept(machine)

      with subtest("O in the menu logs out to the login, and the user can log in again"):
          open_menu()
          machine.send_key("o")
          machine.wait_until_fails(HYPRLAND, timeout=60)
          since = shell_ended(machine)
          wait_for_prompt(machine, "login: ")
          assert owners(machine, "agreety") == ["greeter"], owners(machine, "agreety")
          login(machine, PASSWORD, None)
          wait_for_shell(machine)

      assert_shell_kept(machine, since=since)

      with subtest("Reboot in the menu restarts the VM into the session"):
          before = boot_id()
          state = open_menu()
          click(button(state, "reboot")["rect"])
          event = machine.wait_for_qmp_event(lambda event: event["event"] == "RESET", timeout=dt.timedelta(minutes=5))
          machine.log(f"qmp: {event}")
          assert event["data"]["guest"] is True and event["data"]["reason"] == "guest-reset", event
          # As Machine.reboot does: the guest's root shell comes back with the next boot.
          machine.connected = False
          wait_for_shell(machine)
          assert boot_id() != before

      assert_shell_kept(machine)

      with subtest("P in the menu powers the VM off"):
          open_menu()
          machine.send_key("p")
          event = machine.wait_for_qmp_event(lambda event: event["event"] == "SHUTDOWN", timeout=dt.timedelta(minutes=5))
          machine.log(f"qmp: {event}")
          assert event["data"]["guest"] is True and event["data"]["reason"] == "guest-shutdown", event
          machine.wait_for_shutdown()
    '';
  }
else
  null
