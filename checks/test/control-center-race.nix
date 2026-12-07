# Boots ely.desktop with a long motion.duration.base, so the control center's exit lasts while the test clicks a window beside the leaving drawer, and a stand-in backlight, so the brightness row has a device whose writes go through busctl.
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
  tokens = lib.importJSON ../../design/tokens.json;
  # The drawer's exit lasts motion.duration.base; a long one keeps it leaving while the test clicks beside it.
  base = 20000;
in
if pkgs.stdenv.hostPlatform.isLinux then
  pkgs.testers.runNixOSTest {
    name = "control-center-race";
    nodes.machine = {
      imports = [ desktop.node ];
      ely.desktop.tokens = lib.mkForce (
        lib.recursiveUpdate tokens { motion.duration = { inherit base; }; }
      );
      environment.systemPackages = [ pkgs.wev ];
      # The VM has no backlight: a tmpfs over /sys/class/backlight holds one device directory, at 5 of 10, before the session starts.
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
          echo 10 > /sys/class/backlight/ely-test/max_brightness
          echo 5 > /sys/class/backlight/ely-test/brightness
        '';
      };
    };
    testScript = ''
      ${desktop.pythonHelpers}
      ${desktop.ipcHelpers (lib.getExe' pkgs.quickshell "qs")}
      ${controlCenter.pythonHelpers}

      BASE = ${toString base}
      SH = "${lib.getExe' pkgs.bash "sh"}"
      STDBUF = "${lib.getExe' pkgs.coreutils "stdbuf"}"
      WEV = "${lib.getExe pkgs.wev}"

      start_all()
      wait_for_shell(machine)
      park_pointer()

      with subtest("A click beside the drawer while it leaves reaches the window under it"):
          dispatch(f"hl.dsp.exec_cmd(\"{SH} -c '{STDBUF} -oL {WEV} -f wl_pointer:button > /tmp/wev.log'\")")
          wait_for_output(machine, user_shell("hyprctl -i 0 -j clients"), lambda output: len(json.loads(output)) == 1)
          found = open_settled()
          drawer = on_screen(found["rects"]["drawer"])
          ipc_void("control-center", "close")
          wait_state(lambda found: not found["open"] and found["shown"])
          pointer_at(drawer["x"] / 2, drawer["y"] + drawer["height"] / 2)
          button(True)
          button(False)
          wait_for_output(machine, "cat /tmp/wev.log", lambda output: "(pressed)" in output and "(released)" in output)
          assert state()["shown"] is True, "the exit ended before the click was checked"
          wait_state(lambda found: not found["shown"])
          park_pointer()

      with subtest("The stand-in backlight shows in the brightness row; a busctl that cannot start is logged and leaves the level as it was"):
          found = open_settled()
          assert found["brightness"]["available"] is True and found["brightness"]["percent"] == 50, found["brightness"]
          tab_to("brightness")
          busctl = break_command("busctl")
          for presses in [1, 2]:
              machine.send_key("right")
              wait_for_output(machine, "true", lambda _: len(log_lines("control-center: busctl did not start")) == presses)
          restore_command(busctl)
          found = wait_state(lambda found: found["brightness"]["percent"] == 50)
          assert machine.succeed("cat /sys/class/backlight/ely-test/brightness") == "5\n"
    '';
  }
else
  null
