# ELY Terminal is the session's default terminal: xdg-terminal-exec opens it, its shell takes typed input, and its window is drawn in ElyOS's theme (TASKS.md T52, T73).
{ pkgs, self, ... }:
let
  desktop = import ./lib/desktop.nix {
    inherit pkgs self;
    user = "alice";
  };
  terminal = self.packages.${pkgs.stdenv.hostPlatform.system}.ely-terminal;
in
if pkgs.stdenv.hostPlatform.isLinux then
  pkgs.testers.runNixOSTest {
    name = "ely-terminal";
    nodes.machine.imports = [ desktop.node ];
    extraPythonPackages = python: [ python.pillow ];
    testScript = ''
      ${desktop.pythonHelpers}
      ${desktop.ipcHelpers}
      ${desktop.pointerHelpers}
      ${desktop.imageHelpers}

      APP_ID = "${terminal.appId}"
      MARK = "/tmp/ely-terminal-shell"

      machine.start()
      wait_for_shell(machine)

      with subtest("xdg-terminal-exec picks ELY Terminal"):
          chosen = machine.succeed(user_shell("xdg-terminal-exec --print-id")).strip()
          assert chosen == "${terminal.desktopId}", chosen

      with subtest("The default terminal opens, runs typed commands in its shell and is drawn"):
          screen = monitor()
          # A still screen: no window animations, no wallpaper drift, no blinking cursor, no Ely peeking over the window.
          machine.succeed(user_shell(f"hyprctl -i 0 eval {shlex.quote('hl.config({ animations = { enabled = false } })')}"))
          output = machine.succeed(user_shell(f"{QS} ipc call background toggle 2>&1"))
          assert output == "", repr(output)
          wait_for_output(machine, user_shell(f"{QS} ipc call background pausedScreens"), lambda output: output.strip() != "")
          machine.succeed(user_shell("mkdir -p ~/.config/ELYTerminal && echo '{\"cursor_blink\": false, \"ely\": false}' > ~/.config/ELYTerminal/settings.json"))
          corner = (1, round(screen["height"] / screen["scale"]) - 1)
          pointer_at(*corner)
          wait_for_output(machine, user_shell("hyprctl -i 0 -j cursorpos"), lambda output: abs(json.loads(output)["x"] - corner[0]) <= 2 and abs(json.loads(output)["y"] - corner[1]) <= 2)
          baseline = screenshot("baseline")
          machine.succeed(user_shell("setsid -f xdg-terminal-exec > /tmp/ely-terminal.log 2>&1"))
          clients = wait_json("hyprctl -i 0 -j clients", lambda clients: any(c["class"] == APP_ID and c["mapped"] for c in clients))
          client = next(c for c in clients if c["class"] == APP_ID)
          machine.send_chars(f"echo $$ > {MARK}\n")
          shell = wait_for_output(machine, f"cat {MARK}", lambda output: output.strip().isdigit()).strip()
          assert machine.succeed(f"cat /proc/{shell}/comm").strip() in ("bash", "zsh", "fish"), shell
          (x, y), (width, height) = client["at"], client["size"]
          picture = wait_for_drawn(baseline, (x, y, width, height))
          output = whole_output(machine, "cat /tmp/ely-terminal.log")
          machine.log(output)
          # Its Git panel runs git, which the package puts on its PATH.
          assert "did not start" not in output, output
          picture.save(os.path.join(machine.out_dir, "ely-terminal.png"))

      with subtest("It wears ElyOS's theme from the folder it reads Omarchy's from"):
          assert "omarchy: the theme follows /home/alice/.local/state/omarchy/current/theme/ghostty.conf" in output, output
          # Inside the window, clear of Hyprland's border and rounded corner, below the last line of text.
          corner = pixel(picture, x + width - 24, y + height - 24)
          assert near(corner, rgb("bg")), f"the terminal shows {corner} near its corner, not color.bg {rgb('bg')}"
    '';
  }
else
  null
