# Boots ely.desktop with a slow spring, a slow fade and tall tiles, so the bar's popout closing from the control center lasts while the test clicks a window beside it and a scrolled page fading out can be read and used, and a stand-in backlight, so the brightness row has a device whose writes go through busctl.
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
  tokens = lib.importJSON ../../design/tokens.json;
  # The popout closes on motion.spring; at stiffness 0.5 s⁻² the close takes about 4.1 s (docs/design.md 1.8), longer than the test's few reads around a click beside it.
  stiffness = 0.5;
  # motion.duration.fast, which a page fading out takes, long enough to read the control center while the overview fades.
  fade = 4000;
  # size.controlCenter.tileHeight, tall enough that the overview overflows a 640 by 400 screen and scrolls.
  tileHeight = 160;
  busctlLog = "/run/ely-test-busctl.log";
  busctlGate = "/run/ely-test-busctl-gate";
  # Stands in for busctl: records its arguments, then waits for a line on the gate, so a write stays running until the test lets it end.
  gatedBusctl = pkgs.writeShellScript "ely-test-busctl" ''
    echo "$*" >> ${busctlLog}
    read -r _ < ${busctlGate}
  '';
in
if pkgs.stdenv.hostPlatform.isLinux then
  pkgs.testers.runNixOSTest {
    name = "control-center-race";
    nodes.machine = {
      imports = [ desktop.node ];
      ely.desktop.tokens = lib.mkForce (
        lib.recursiveUpdate tokens {
          motion.spring = { inherit stiffness; };
          motion.duration.fast = fade;
          size.controlCenter = { inherit tileHeight; };
        }
      );
      environment.systemPackages = [ pkgs.wev ];
      # The VM has no backlight: a tmpfs over /sys/class/backlight holds one device directory, at 50 of 100, before the session starts.
      systemd.services.ely-test-backlight = {
        wantedBy = [ "multi-user.target" ];
        before = [ "greetd.service" ];
        path = [ pkgs.util-linux ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
        };
        script = ''
          mount -t tmpfs ely-test-backlight /sys/class/backlight
          mkdir /sys/class/backlight/ely-test
          echo 100 > /sys/class/backlight/ely-test/max_brightness
          echo 50 > /sys/class/backlight/ely-test/brightness
        '';
      };
    };
    testScript = ''
      import re

      ${desktop.pythonHelpers}
      ${desktop.ipcHelpers}
      ${desktop.pointerHelpers}
      ${controlCenter.pythonHelpers}

      BUSCTL_LOG = "${busctlLog}"
      BUSCTL_GATE = "${busctlGate}"
      GATED_BUSCTL = "${gatedBusctl}"
      # The brightness row's command, as the shell runs it.
      SET_BRIGHTNESS = "/etc/ely/shell/modules/control-center/set-brightness.sh"
      SH = "${lib.getExe' pkgs.bash "sh"}"
      STDBUF = "${lib.getExe' pkgs.coreutils "stdbuf"}"
      WEV = "${lib.getExe pkgs.wev}"

      start_all()
      wait_for_shell(machine)
      park_pointer()

      with subtest("On a 640 by 400 screen the scrolled overview fading out for the performance tab keeps its room and its scroll and takes no keys or clicks; chosen again once it has gone, it is at its top, and while the performance page fades out a click does not reach the overview's tiles (section 10)"):
          set_scale(2)
          found = open_settled()
          assert found["scroll"]["content"] > found["scroll"]["height"], found["scroll"]
          # The VM has no sound card, so the brightness row is the slider at the bottom.
          tab_to("brightness")
          found = wait_state(lambda found: found["scroll"]["y"] > 0)
          scrolled, percent, dnd = found["scroll"]["y"], found["brightness"]["percent"], found["tiles"]["dnd"]["on"]
          click(on_screen(found["rects"]["performance"]))
          found = wait_state(lambda found: found["tab"] == "performance" and 0 < found["overviewOpacity"] < 1)
          pages, overview, tile = found["rects"]["pages"], found["rects"]["overviewPage"], found["rects"]["dnd"]
          assert overview["height"] > 0 and pages["height"] >= overview["height"] and pages["width"] >= overview["width"], (pages, overview)
          assert not found["overviewEnabled"] and found["focused"] != "brightness" and found["scroll"]["y"] == scrolled, found
          machine.send_key("right")
          # The part of the DND tile the scroll leaves inside the page area.
          top, bottom = max(tile["y"], pages["y"]), min(tile["y"] + tile["height"], pages["y"] + pages["height"])
          assert bottom > top, (tile, pages)
          click(on_screen({"x": tile["x"], "y": top, "width": tile["width"], "height": bottom - top}))
          found = state()
          assert 0 < found["overviewOpacity"] < 1 and found["scroll"]["y"] == scrolled, found
          assert found["brightness"]["percent"] == percent and found["tiles"]["dnd"]["on"] == dnd, found
          found = wait_state(lambda found: found["overviewOpacity"] == 0)
          click(on_screen(found["rects"]["overview"]))
          # The performance page fades out over the slow fade, disabled; a click on the DND tile meanwhile must not pass through it. The popout still grows on the slow spring, so the tile's hover shows the click was on it.
          found = wait_state(lambda found: found["tab"] == "overview" and found["overviewOpacity"] == 1 and found["blocking"])
          click(on_screen(found["rects"]["dnd"]))
          found = state()
          assert found["blocking"] and found["tiles"]["dnd"]["hovered"] and found["tiles"]["dnd"]["on"] == dnd, found
          found = wait_state(lambda found: found["settled"] and not found["blocking"])
          assert found["scroll"]["y"] == 0, found["scroll"]
          click(on_screen(found["rects"]["dnd"]))
          wait_state(lambda found: found["tiles"]["dnd"]["on"] != dnd)
          click(on_screen(found["rects"]["dnd"]))
          wait_state(lambda found: found["tiles"]["dnd"]["on"] == dnd)
          close_gone()
          set_scale(1)
          park_pointer()

      # The state once the overview's scroll has stayed put between two reads.
      def wait_scroll_rests(found):
          rested = [found]

          def check(last_try):
              later = state()
              still = later["scroll"]["y"] == rested[-1]["scroll"]["y"]
              rested.append(later)
              if last_try and not still:
                  raise AssertionError(f"the overview's scroll did not rest: {[s['scroll']['y'] for s in rested[-5:]]}")
              return still

          retry(check, timeout=dt.timedelta(seconds=60))
          return rested[-1]

      with subtest("On a 640 by 400 screen a tile's hover follows the overview scrolling under a still pointer: the wheel scrolls the DND tile from under the pointer and back (2.10)"):
          set_scale(2)
          found = open_settled()
          pages, tile = found["rects"]["pages"], found["rects"]["dnd"]
          # Just above the tile's lower edge inside the page area, so a short scroll takes the tile from under the pointer; right of the slider tracks, whose wheel steps the slider, so however far the wheel scrolls the page the wheel back scrolls it too.
          bottom = min(tile["y"] + tile["height"], pages["y"] + pages["height"])
          assert bottom - tile["y"] > 12, (tile, pages)
          tracks = max(found["rects"][name]["x"] + found["rects"][name]["width"] for name in ["volumeTrack", "brightnessTrack"])
          assert tile["x"] + tile["width"] - tracks > 16, (tile, tracks)
          spot = centre(on_screen({"x": tracks, "y": bottom - 8, "width": tile["x"] + tile["width"] - tracks, "height": 4}))
          pointer_at(*spot)
          wait_state(lambda found: found["tiles"]["dnd"]["hovered"])
          for _ in range(5):
              machine.send_monitor_command("mouse_move 0 0 -1")
          found = wait_scroll_rests(wait_state(lambda found: found["scroll"]["y"] > 0))
          moved = on_screen(found["rects"]["dnd"])
          assert not (moved["y"] <= spot[1] < moved["y"] + moved["height"]), (moved, spot, found["scroll"])
          assert found["tiles"]["dnd"]["hovered"] is False, found["tiles"]["dnd"]
          # The wheel flicks; twice as many notches up reach the top.
          for _ in range(10):
              machine.send_monitor_command("mouse_move 0 0 1")
          found = wait_scroll_rests(wait_state(lambda found: found["scroll"]["y"] == 0))
          assert found["tiles"]["dnd"]["hovered"] is True, found["tiles"]["dnd"]
          close_gone()
          set_scale(1)
          park_pointer()

      with subtest("Grown into the AI panel and closed again in one turn while it moves, the popout only closes (TASKS.md T77f)"):
          # The shell mostly reads both events in one turn; when it does not, or the popout has stopped moving, the case has not come up.
          for _ in range(5):
              start = len(log_lines("bar: popout "))
              ipc_void("control-center", "open")
              # Drawn, as an undrawn popout closes without a motion.
              wait_for_output(machine, "true", lambda _: bar_state()["popout"]["rect"]["height"] > 0)
              dispatch("function() hl.plugin.ely.ai() hl.plugin.ely.ai() end")
              wait_for_output(machine, "true", lambda _: bar_state()["popout"]["engaged"] is False)
              text = "\n".join(line for line in log_lines("bar: popout ")[start:] if "motion waits" not in line)
              between, after = re.split(r"growing from control into chat|opening on chat", text)[1].split("closing from chat")
              if "motion starts from" in between or "motion interrupted" not in after:
                  continue
              assert re.findall(r"popout (\w+) motion starts from", after) == ["close"], text
              break
          else:
              raise AssertionError("the shell read no pair of 5 in one turn while the popout moved")

      with subtest("A click beside the popout while it closes from the control center reaches the window under it"):
          dispatch(f"hl.dsp.exec_cmd(\"{SH} -c '{STDBUF} -oL {WEV} -f wl_pointer:button > /tmp/wev.log'\")")
          wait_for_output(machine, user_shell("hyprctl -i 0 -j clients"), lambda output: len(json.loads(output)) == 1)
          found = open_settled()
          drawer = on_screen(found["rects"]["view"])
          ipc_void("control-center", "close")
          wait_state(lambda found: not found["open"] and found["shown"])
          pointer_at(drawer["x"] / 2, drawer["y"] + drawer["height"] / 2)
          button(True)
          button(False)
          assert state()["shown"] is True, "the exit ended before the click was checked"
          wait_for_output(machine, "cat /tmp/wev.log", lambda output: "(pressed)" in output and "(released)" in output)
          wait_state(lambda found: not found["shown"])
          park_pointer()

      # The stand-in busctl's calls, as [device, level].
      def busctl_calls():
          return [line.split()[-2:] for line in whole_output(machine, f"cat {BUSCTL_LOG}").splitlines()]

      def wait_busctl_calls(count):
          wait_for_output(machine, f"cat {BUSCTL_LOG}", lambda output: len(output.splitlines()) == count, whole=True)

      # Lets the running stand-in busctl end.
      def release_busctl():
          machine.succeed(f"echo go > {BUSCTL_GATE}")

      def wait_writes_idle():
          wait_state(lambda found: found["brightnessWrites"]["running"] is None)

      # Replaces every backlight with one device at level of maximum; like a kernel device, it appears with its files already there.
      def set_backlight(name, maximum, level):
          staging = "/sys/class/backlight/.ely-test-staging"
          machine.succeed(f"mkdir {staging} && echo {maximum} > {staging}/max_brightness && echo {level} > {staging}/brightness && rm -r /sys/class/backlight/* && mv {staging} /sys/class/backlight/{name}")

      # How often the shell has listed /sys/class/backlight again; a change it is not told about leaves this as it was.
      def rescans():
          return len(log_lines("control-center: backlight devices:"))

      with subtest("A same-name backlight with another maximum, replaced without any event the shell sees, gets the waiting write at its own maximum"):
          machine.succeed(f"install -m 666 /dev/null {BUSCTL_LOG} && mkfifo -m 666 {BUSCTL_GATE}")
          busctl = replace_command("busctl", GATED_BUSCTL)
          found = open_settled()
          assert found["brightness"]["available"] is True and found["brightness"]["percent"] == 50, found["brightness"]
          tab_to("brightness")
          machine.send_key("right")
          wait_busctl_calls(1)
          machine.send_key("left")
          wait_state(lambda found: found["brightnessWrites"]["waiting"] is not None)
          listed = rescans()
          # Writing inside the device's directory changes nothing in /sys/class/backlight itself, so its watcher reports nothing, as with a real sysfs replacement.
          machine.succeed("echo 10 > /sys/class/backlight/ely-test/max_brightness && echo 3 > /sys/class/backlight/ely-test/brightness")
          release_busctl()
          wait_busctl_calls(2)
          release_busctl()
          wait_writes_idle()
          assert busctl_calls() == [["ely-test", "55"], ["ely-test", "5"]], busctl_calls()
          # Each ended call reads the shown level again.
          wait_state(lambda found: found["brightness"]["available"] and found["brightness"]["percent"] == 30)
          assert rescans() == listed, (rescans(), listed)

      with subtest("A waiting write equal to the running one still runs, so a backlight replaced without any event the shell sees gets it at its own maximum"):
          set_backlight("ely-test", 100, 50)
          wait_state(lambda found: found["brightness"]["available"] and found["brightness"]["percent"] == 50)
          calls = len(busctl_calls())
          tab_to("brightness")
          machine.send_key("right")
          wait_busctl_calls(calls + 1)
          # The row still shows 50%, so Right asks for 55% again.
          machine.send_key("right")
          wait_state(lambda found: found["brightnessWrites"] == {"running": 55, "waiting": 55})
          listed = rescans()
          machine.succeed("echo 10 > /sys/class/backlight/ely-test/max_brightness && echo 3 > /sys/class/backlight/ely-test/brightness")
          release_busctl()
          wait_busctl_calls(calls + 2)
          release_busctl()
          wait_writes_idle()
          assert busctl_calls()[calls:] == [["ely-test", "55"], ["ely-test", "6"]], busctl_calls()
          assert rescans() == listed, (rescans(), listed)

      with subtest("A backlight gone without any event the shell sees fails the write with the reason logged, and the row turns unavailable"):
          calls = len(busctl_calls())
          listed = rescans()
          # An empty tmpfs over the directory hides the device; mounting sends the watched directory no event.
          machine.succeed("mount -t tmpfs ely-test-empty /sys/class/backlight")
          found = wait_state(lambda found: found["focused"] == "brightness")
          assert found["brightness"]["available"] is True, found["brightness"]
          machine.send_key("right")
          wait_for_output(machine, "true", lambda _: any("no backlight in /sys/class/backlight" in line for line in log_lines("control-center: set-brightness.sh")))
          wait_writes_idle()
          wait_state(lambda found: found["brightness"]["available"] is False)
          assert len(busctl_calls()) == calls, busctl_calls()
          assert rescans() == listed, (rescans(), listed)
          machine.succeed("umount /sys/class/backlight")

      with subtest("A backlight replaced while a write waits, under the same name or another, gets the waiting write at its own maximum"):
          set_backlight("ely-test", 100, 50)
          wait_state(lambda found: found["brightness"]["available"] and found["brightness"]["percent"] == 50)
          calls = len(busctl_calls())
          tab_to("brightness")
          machine.send_key("right")
          wait_busctl_calls(calls + 1)
          machine.send_key("left")
          wait_state(lambda found: found["brightnessWrites"]["waiting"] is not None)
          set_backlight("ely-test", 10, 3)
          wait_state(lambda found: found["brightness"]["available"] and found["brightness"]["percent"] == 30)
          release_busctl()
          wait_busctl_calls(calls + 2)
          release_busctl()
          wait_writes_idle()
          tab_to("brightness")
          machine.send_key("right")
          wait_busctl_calls(calls + 3)
          machine.send_key("left")
          wait_state(lambda found: found["brightnessWrites"]["waiting"] is not None)
          set_backlight("ely-test-b", 10, 2)
          wait_state(lambda found: found["brightness"]["available"] and found["brightness"]["percent"] == 20)
          release_busctl()
          wait_busctl_calls(calls + 4)
          release_busctl()
          wait_writes_idle()
          assert busctl_calls()[calls:] == [["ely-test", "55"], ["ely-test", "5"], ["ely-test", "4"], ["ely-test-b", "3"]], busctl_calls()
          restore_command(busctl)

      with subtest("The brightness row's command that cannot start is logged and leaves the level as it was"):
          set_backlight("ely-test", 100, 50)
          found = wait_state(lambda found: found["brightness"]["available"] and found["brightness"]["percent"] == 50)
          tab_to("brightness")
          script = break_command(SET_BRIGHTNESS)
          for presses in [1, 2]:
              machine.send_key("right")
              wait_for_output(machine, "true", lambda _: len(log_lines("control-center: set-brightness.sh did not start")) == presses)
          restore_command(script)
          wait_writes_idle()
          found = wait_state(lambda found: found["brightness"]["percent"] == 50)
          assert machine.succeed("cat /sys/class/backlight/ely-test/brightness") == "50\n"
      assert_shell_kept(machine)
    '';
  }
else
  null
