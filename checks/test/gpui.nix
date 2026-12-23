# Starts the GPUI probe (pkgs/ely-gpui-probe) in the session of the software-rendered test VM: it follows ElyOS's theme, and its window maps and shows color.bg with the icon drawn over it (TASKS.md T41, T73).
{ pkgs, self, ... }:
let
  desktop = import ./lib/desktop.nix {
    inherit pkgs self;
    user = "alice";
  };
  probe = self.packages.${pkgs.stdenv.hostPlatform.system}.ely-gpui-probe;
in
if pkgs.stdenv.hostPlatform.isLinux then
  pkgs.testers.runNixOSTest {
    name = "gpui";
    nodes.machine = {
      imports = [ desktop.node ];
      environment.systemPackages = [ probe ];
    };
    extraPythonPackages = python: [ python.pillow ];
    testScript = ''
      import re

      ${desktop.pythonHelpers}
      ${desktop.ipcHelpers}
      ${desktop.pointerHelpers}
      ${desktop.imageHelpers}

      LOG = "/tmp/ely-gpui-probe.log"
      # Inside the window, clear of Hyprland's border and rounded corner.
      INSET = 24

      machine.start()
      wait_for_shell(machine)

      with subtest("The probe's window maps and shows the logged background with the icon over it"):
          screen = monitor()
          scale = screen["scale"]
          # The screen changes once, when the window shows: no window animations, no wallpaper drift, the pointer outside the window.
          machine.succeed(user_shell(f"hyprctl -i 0 eval {shlex.quote('hl.config({ animations = { enabled = false } })')}"))
          output = machine.succeed(user_shell(f"{QS} ipc call background toggle 2>&1"))
          assert output == "", repr(output)
          wait_for_output(machine, user_shell(f"{QS} ipc call background pausedScreens"), lambda output: output.strip() != "")
          corner = (1, round(screen["height"] / scale) - 1)
          pointer_at(*corner)
          wait_for_output(machine, user_shell("hyprctl -i 0 -j cursorpos"), lambda output: abs(json.loads(output)["x"] - corner[0]) <= 2 and abs(json.loads(output)["y"] - corner[1]) <= 2)
          baseline = screenshot("baseline")
          started = time.monotonic()
          machine.succeed(user_shell(f"setsid -f ely-gpui-probe > {LOG} 2>&1"))
          try:
              clients = wait_json("hyprctl -i 0 -j clients", lambda clients: any(c["class"] == "ely-gpui-probe" and c["mapped"] for c in clients))
              mapped = time.monotonic()
              logged = re.search(r"ely-gpui-probe: background #([0-9a-f]{6})", wait_for_output(machine, f"cat {LOG}", lambda output: "background #" in output, whole=True))
          finally:
              machine.log(machine.succeed(f"cat {LOG}"))
          assert logged is not None, "the probe logged no background colour"
          assert "omarchy: wearing elyos, Dark" in whole_output(machine, f"cat {LOG}"), "the probe does not wear ElyOS's theme"
          background = logged.group(1)
          client = next(c for c in clients if c["class"] == "ely-gpui-probe")
          (x, y), (width, height) = client["at"], client["size"]
          picture = wait_for_drawn(baseline, (x, y, width, height))
          machine.log(f"window {client}: mapped {round(mapped - started, 1)} s and drawn {round(time.monotonic() - started, 1)} s after the start")
          picture.save(os.path.join(machine.out_dir, "gpui-probe.png"))
          expected = tuple(int(background[i:i + 2], 16) for i in (0, 2, 4))
          assert expected == rgb("bg"), f"the probe's background #{background} is not color.bg"

          def at(px, py):
              return picture.getpixel((int(px * scale), int(py * scale)))

          edge = at(x + width - INSET, y + height - INSET)
          middle = [at(x + width / 2 + dx, y + height / 2 + dy) for dx in range(-8, 9) for dy in range(-8, 9)]
          assert near(edge, expected), f"the window shows {edge} near its corner, not #{background}"
          assert any(not near(point, expected) for point in middle), f"the window's centre is all #{background}: no icon"
    '';
  }
else
  null
