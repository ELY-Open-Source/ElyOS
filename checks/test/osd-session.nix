# Boots ely.desktop and checks the OSD (docs/design.md section 12) and the session menu (section 13) as the session user: volume changes show the ely-osd capsule with the new value and it leaves again, mute and more than 100%, no brightness OSD without a backlight, the last of several brightness requests read, none while the control center is open; the menu opened by mouse and by its shortcuts over the whole screen with the keyboard, its focus keys, an action in flight across closing and reopening that fails, a lock that cannot start, one that never locks and one whose hyprctl hangs ignoring TERM, then lock, log out, reboot and power off from it.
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
    testScript = ''
      import datetime
      import time
      from typing import Any

      ${desktop.pythonHelpers}
      ${desktop.ipcHelpers (lib.getExe' pkgs.quickshell "qs")}
      ${desktop.agreetyHelpers}

      TOKENS = json.load(open("${../../design/tokens.json}"))
      STRINGS = json.load(open("${../../shell/strings/zh_CN.json}"))
      WPCTL = "${lib.getExe' pkgs.wireplumber "wpctl"}"
      SLEEP = "${lib.getExe' pkgs.coreutils "sleep"}"
      FLOCK = "${lib.getExe' pkgs.util-linux "flock"}"
      SYSTEMD_CAT = "${lib.getExe' pkgs.systemd "systemd-cat"}"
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
      BAR_HEIGHT = TOKENS["size"]["bar"]["height"]
      NO_BACKLIGHT = "osd: no backlight device, the brightness OSD stays hidden"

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

      def reserved_unchanged():
          assert monitor()["reserved"] == [0, BAR_HEIGHT, 0, 0], monitor()["reserved"]

      # A real pointer: the VM's USB tablet, driven through QMP with absolute coordinates (0–0x7fff across the screen).
      # QMPSession.send declares its arguments as dict[str, str], but input-send-event takes a list of events.
      def send_events(events):
          qmp = machine.qmp_client
          assert qmp is not None
          arguments: Any = {"events": events}
          qmp.send("input-send-event", arguments)

      def click(rect):
          screen = monitor()
          x = (rect["x"] + rect["width"] / 2) * screen["scale"]
          y = (rect["y"] + rect["height"] / 2) * screen["scale"]
          send_events([{"type": "abs", "data": {"axis": axis, "value": round(position / size * 0x7FFF)}} for axis, position, size in [("x", x, screen["width"]), ("y", y, screen["height"])]])
          for down in [True, False]:
              send_events([{"type": "btn", "data": {"down": down, "button": "left"}}])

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

      def start_confirm_times():
          machine.succeed(f"rm -f {TIMES} && systemd-run --collect --unit=ely-test-confirm-times --property=StandardOutput=file:{TIMES} --property=StandardError=file:{TIMES} {CONFIRM_TIMES} '{CONFIRM_PROCESSES}'")

      def assert_deadline_failure(number, what):
          """Assert on the guest's clock that the lock confirmation ended at its deadline, that the shell's number-th deadline failure reached the journal no earlier than that deadline and less than LATENCY after it, and that nothing the confirmation started outlived one query's limit after it.

          /proc/<pid>/stat's start, /proc/uptime and the journal's __MONOTONIC_TIMESTAMP (taken when journald receives the line from the main shell, started under systemd-cat) all count from boot; a VM that never suspends keeps CLOCK_BOOTTIME and CLOCK_MONOTONIC equal.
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
      machine.succeed(QUICKSHELL.replace("pgrep", "pkill", 1))
      machine.wait_until_fails(QUICKSHELL, timeout=60)
      # Only for the journal's timestamps of the shell's log (assert_deadline_failure): this test's main shell writes to the journal as ely-shell.
      dispatch(f'hl.dsp.exec_cmd("{SYSTEMD_CAT} --identifier=ely-shell /run/current-system/sw/bin/ely-shell")')
      wait_for_shell(machine)
      machine.wait_until_succeeds(user_shell(f"{WPCTL} inspect @DEFAULT_AUDIO_SINK@"), timeout=60)
      wait_bar(lambda state: state["status"]["volume"]["ready"])
      volume("set-mute", "@DEFAULT_AUDIO_SINK@", "0")

      with subtest("A volume change opens the ely-osd layer showing the new volume, then closes it"):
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
          assert (state["entrances"], state["kind"], state["glyph"], state["value"], state["label"], state["fill"]) == (entrances + 1, "volume", "volume_down", "30", fill("osd.volume.label", percent=30), 0.3), state
          state = wait_osd(closed)
          assert state["entrances"] == entrances + 1, state
          assert layers("ely-osd") == [], layers("ely-osd")

      with subtest("Changes while shown update the capsule without a new entrance; more than 100% reads as it is with the fill full, mute reads osd.volume.muted"):
          entrances = wait_osd(closed)["entrances"]
          # Both within motion.duration.osdHold of each other.
          machine.succeed(user_shell(f"{WPCTL} set-volume @DEFAULT_AUDIO_SINK@ 0.6 && {WPCTL} set-volume @DEFAULT_AUDIO_SINK@ 1.2"))
          state = wait_osd(lambda state: closed(state) and state["value"] == "120")
          assert (state["entrances"], state["glyph"], state["fill"], state["label"], state["fillColor"]) == (entrances + 1, "volume_up", 1, fill("osd.volume.label", percent=120), TOKENS["color"]["fg"]), state
          volume("set-mute", "@DEFAULT_AUDIO_SINK@", "1")
          state = wait_osd(lambda state: closed(state) and state["entrances"] == entrances + 2)
          assert (state["glyph"], state["value"], state["fillColor"]) == ("volume_off", STRINGS["osd.volume.muted"], TOKENS["color"]["fgDisabled"]), state
          volume("set-mute", "@DEFAULT_AUDIO_SINK@", "0")
          wait_osd(lambda state: closed(state) and state["entrances"] == entrances + 3)

      with subtest("While shown the capsule sits at the bottom centre above size.osd.bottomOffset and reserves nothing (screenshot)"):
          # Volume changes without pause keep the capsule up for the checks and the screenshot.
          machine.succeed(user_shell(f"nohup sh -c 'while :; do {WPCTL} set-volume @DEFAULT_AUDIO_SINK@ 0.62; {WPCTL} set-volume @DEFAULT_AUDIO_SINK@ 0.63; done' > /dev/null 2>&1 &"))
          state = wait_osd(lambda state: state["settled"])
          [layer] = layers("ely-osd")
          screen = monitor()
          capsule = state["capsule"]
          assert capsule["width"] == TOKENS["size"]["osd"]["width"] and capsule["height"] == TOKENS["size"]["osd"]["height"], capsule
          left = layer["x"] + capsule["x"]
          bottom = layer["y"] + capsule["y"] + capsule["height"]
          assert left * 2 + capsule["width"] == screen["width"] / screen["scale"], (layer, capsule, screen)
          assert bottom == screen["height"] / screen["scale"] - TOKENS["size"]["osd"]["bottomOffset"], (layer, capsule, screen)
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
          assert closed(state) and state["kind"] == "volume" and state["entrances"] == before["entrances"], state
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
          assert state["brightnessReading"] and (state["kind"], state["value"]) == ("brightness", "40"), state
          # Waits for the second read to open the FIFO.
          machine.succeed(f"timeout 30 sh -c 'echo 70 > {BACKLIGHT}/brightness'")
          state = wait_osd(lambda state: state["brightnessChecks"] == before["brightnessChecks"] + 2)
          assert not state["brightnessReading"] and (state["kind"], state["glyph"], state["value"], state["label"], state["entrances"]) == ("brightness", "brightness_medium", "70", fill("osd.brightness.label", percent=70), before["entrances"] + 1), state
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

      with subtest("The bar's session button opens ely-session over the whole screen with the keyboard and lock focused"):
          wait_session(closed)
          bar = wait_bar(lambda state: True)
          click(bar["rects"]["session"])
          state = wait_session(lambda state: ready(state) and state["focused"] == "lock")
          assert state["greeting"] == fill("session.greeting", user=USER) and state["hint"] == STRINGS["session.hint"] and not state["error"] and state["pointerInput"], state
          assert [(item["name"], item["label"], item["glyph"]) for item in state["buttons"]] == [("lock", STRINGS["session.lock"], "lock"), ("logout", STRINGS["session.logout"], "logout"), ("reboot", STRINGS["session.reboot"], "restart_alt"), ("poweroff", STRINGS["session.poweroff"], "power_settings_new")], state["buttons"]
          size = TOKENS["size"]["session"]["button"]
          rects = [item["rect"] for item in state["buttons"]]
          assert all(rect["width"] == size and rect["height"] == size for rect in rects), rects
          assert all(rects[i + 1]["x"] - rects[i]["x"] == size + TOKENS["space"]["lg"] for i in range(3)), rects
          screen = monitor()
          [layer] = layers("ely-session")
          assert (layer["x"], layer["y"], layer["w"], layer["h"]) == (0, 0, screen["width"] / screen["scale"], screen["height"] / screen["scale"]), layer
          reserved_unchanged()

      with subtest("Letters with a modifier do nothing; arrows and Tab move the focus ring; the power-off icon turns color.danger when focused; Esc closes and lets the pointer through at once"):
          xxs = TOKENS["space"]["xxs"]
          # Handled before the arrow after them, so once that moved the focus they have been ignored.
          for key in ["ctrl-r", "ctrl-p", "ctrl-o", "ctrl-l", "alt-r", "shift-p"]:
              machine.send_key(key)
          for key, name in [("right", "logout"), ("tab", "reboot"), ("shift-tab", "logout"), ("left", "lock"), ("left", "poweroff")]:
              machine.send_key(key)
              state = wait_session(lambda state: state["focused"] == name and state["ring"]["x"] == button(state, name)["rect"]["x"] - xxs)
          assert button(state, "poweroff")["iconColor"] == TOKENS["color"]["danger"], state
          assert button(state, "lock")["iconColor"] == TOKENS["color"]["fg"], state
          assert state["busy"] == "" and ready(state), state
          machine.send_key("esc")
          state = wait_session(lambda state: not state["shown"])
          assert not state["pointerInput"], state
          wait_session(closed)
          assert layers("ely-session") == [], layers("ely-session")

      with subtest("CTRL+ALT+Delete opens the menu, and clicking outside the buttons closes it"):
          machine.send_key("ctrl-alt-delete")
          state = wait_session(lambda state: ready(state) and state["focused"] == "lock")
          click({"x": 0, "y": monitor()["height"] / monitor()["scale"] - 1, "width": 0, "height": 0})
          wait_session(closed)

      with subtest("Screenshot of the session menu"):
          open_menu()
          machine.screenshot("session-menu")
          machine.send_key("esc")
          wait_session(closed)

      with subtest("An action in flight stays across closing and reopening, other actions wait for it, and its failure shows session.error.action_failed with its error, then the hint again"):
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
          assert state["busy"] == "reboot" and [item["waiting"] for item in state["buttons"]] == [False, False, True, False], state
          # P is ignored while reboot is in flight: once the Esc after it has closed the menu, reboot is still the action in flight.
          machine.send_key("p")
          machine.send_key("esc")
          wait_session(closed)
          state = open_menu()
          assert state["busy"] == "reboot" and not state["error"], state
          machine.succeed("systemctl kill --signal=SIGCONT polkit.service")
          failed = fill("session.error.action_failed", action=STRINGS["session.reboot"], detail="")
          state = wait_session(lambda state: state["error"])
          machine.log(state["hint"])
          assert state["busy"] == "" and state["hint"].startswith(failed) and len(state["hint"]) > len(failed), state
          assert all(not item["waiting"] for item in state["buttons"]), state
          machine.succeed("systemctl stop ely-test-inhibit")
          wait_session(lambda state: not state["error"] and state["hint"] == STRINGS["session.hint"])
          machine.send_key("esc")
          wait_session(closed)

      with subtest("Lock fails with session.error.action_failed and the check's reason when the lock screen cannot start, and the menu stays"):
          [signature] = machine.succeed(user_shell("ls $XDG_RUNTIME_DIR/hypr")).split()
          # Holding the instance's lock file makes the lock screen's unit fail at once, under a name that is no lock unit's.
          holder = f"{FLOCK} $XDG_RUNTIME_DIR/ely-lock-{signature}.lock {SLEEP} infinity"
          machine.succeed(user_shell(f"systemd-run --user --unit=ely-test-lock-holder {holder}"))
          open_menu()
          machine.send_key("l")
          state = wait_session(lambda state: state["error"])
          reason = f"no lock screen unit ely-lock-{signature}-*.service is active or activating and the session is not locked"
          assert ready(state) and state["busy"] == "" and state["hint"] == fill("session.error.action_failed", action=STRINGS["session.lock"], detail=reason), state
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
          state = wait_session(lambda state: state["error"])
          assert ready(state) and state["busy"] == "" and state["hint"] == fill("session.error.action_failed", action=STRINGS["session.lock"], detail=""), state
          assert all(not item["waiting"] for item in state["buttons"]), state
          assert_deadline_failure(1, "the unit that never locks")
          assert machine.succeed(user_shell(f"systemctl --user is-active {unit}")) == "active\n"
          assert machine.succeed(user_shell("hyprctl -i 0 locked")) == "false\n"
          machine.succeed(user_shell(f"systemctl --user stop {unit}"))
          # Keys move the focus again, which they do only with no action in flight.
          machine.send_key("right")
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
              state = wait_session(lambda state: state["busy"] == "" and state["error"])
              assert ready(state) and state["hint"] == fill("session.error.action_failed", action=STRINGS["session.lock"], detail=""), state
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
          wait_session(closed)
          wait_for_output(machine, user_shell("hyprctl -i 0 locked"), lambda output: output == "true\n")
          # The lock screen's own state, once its card has the keyboard.
          wait_for_output(machine, user_shell("env -u QS_CONFIG_PATH " + qs_line("ipc", "-p", "/etc/ely/lock", "call", "--", "lock", "state")), lambda output: output.startswith("{") and json.loads(output)["card"]["windowActive"] and json.loads(output)["card"]["focused"])
          machine.send_chars(PASSWORD + "\n")
          wait_for_output(machine, user_shell("hyprctl -i 0 locked"), lambda output: output == "false\n")

      with subtest("O in the menu logs out to the login, and the user can log in again"):
          open_menu()
          machine.send_key("o")
          machine.wait_until_fails(HYPRLAND, timeout=60)
          wait_for_prompt(machine, "login: ")
          assert owners(machine, "agreety") == ["greeter"], owners(machine, "agreety")
          login(machine, PASSWORD, None)
          wait_for_shell(machine)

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
