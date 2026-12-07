# Boots ely.desktop and checks the token wiring: Hyprland options, the nine IPC targets, the wallpaper layer, fonts and their licenses, strings and dates.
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
    name = "theme";
    nodes.machine = {
      imports = [ desktop.node ];
    };
    extraPythonPackages = python: [ python.pillow ];
    testScript = ''
      import json
      import re
      from PIL import Image, ImageChops, ImageStat

      ${desktop.pythonHelpers}

      TOKENS = json.load(open("${../../design/tokens.json}"))
      STRINGS = json.load(open("${../../shell/strings/zh_CN.json}"))
      QS = "${lib.getExe' pkgs.quickshell "qs"}"
      FC_MATCH = "${lib.getExe' pkgs.fontconfig "fc-match"}"
      TARGETS = {"background", "bar", "launcher", "notifications", "control-center", "ai-panel", "osd", "session", "lock"}
      FONT_LICENSES = {"inter": "LICENSE.txt", "noto-fonts-cjk-sans": "LICENSE", "jetbrains-mono": "OFL.txt", "material-symbols": "LICENSE"}

      def option(name):
          reply = json.loads(machine.succeed(user_shell(f"hyprctl -i 0 -j getoption {name}")))
          machine.log(f"{name}: {reply}")
          return reply

      def gradient(hex_color, alpha):
          return f"{round(alpha * 255):02x}{hex_color.lstrip('#').lower()} 0deg"

      def ipc(target, *args):
          return machine.succeed(user_shell(" ".join([QS, "ipc", "call", target, *args]))).strip()

      def screenshot(path):
          machine.screenshot(path)
          return Image.open(path).convert("RGB")

      start_all()
      machine.wait_for_unit("greetd.service")
      wait_for_shell(machine)

      with subtest("Hyprland reads back the token values and reports no config errors"):
          assert option("decoration:rounding")["int"] == TOKENS["radius"]["xl"]
          assert option("general:border_size")["int"] == TOKENS["border"]["width"]["window"]
          assert option("general:col.active_border")["gradient"] == gradient(TOKENS["color"]["focus"], 1)
          assert option("general:col.inactive_border")["gradient"] == gradient(TOKENS["color"]["border"], 1)
          for name, token in [("general:gaps_in", "xs"), ("general:gaps_out", "sm")]:
              sides = [int(side) for side in option(name)["css"].split()]
              assert sides and all(side == TOKENS["space"][token] for side in sides), (name, sides)
          assert option("decoration:blur:enabled")["bool"] is True
          assert option("decoration:blur:size")["int"] == TOKENS["blur"]["size"]
          assert option("decoration:blur:passes")["int"] == TOKENS["blur"]["passes"]
          shadow = TOKENS["shadow"]["floating"][-1]
          assert option("decoration:shadow:range")["int"] == shadow["blur"]
          assert option("decoration:shadow:offset")["vec2"] == [shadow["x"], shadow["y"]]
          assert option("decoration:shadow:color")["gradient"] == gradient(TOKENS["color"]["shadow"], shadow["opacity"])
          errors = machine.succeed(user_shell("hyprctl -i 0 configerrors")).strip()
          assert errors == "", f"Hyprland config errors: {errors}"

      with subtest("The shell registers exactly the nine IPC targets of docs/design.md section 2.1"):
          shown = machine.succeed(user_shell(f"{QS} ipc show"))
          machine.log(shown)
          targets = set(re.findall(r"^target (\S+)$", shown, re.MULTILINE))
          assert targets == TARGETS, targets

      with subtest("A placeholder module's toggle returns successfully"):
          ipc("launcher", "toggle")

      with subtest("Strings reads zh_CN.json and dates come out in Chinese"):
          assert ipc("background", "text", "common.close") == STRINGS["common.close"]
          formatted = ipc("background", "formatDate", "2026-12-07T14:32:00", "common.format.date_long")
          machine.log(formatted)
          assert formatted == "12月7日 星期一", formatted

      with subtest("With the drift paused the wallpaper is a still, non-flat picture and the only ely-* layer"):
          ipc("background", "toggle")
          before = screenshot(os.path.join(os.environ["TMPDIR"], "paused.png"))
          machine.screenshot("theme")
          picture = Image.open(os.path.join(machine.out_dir, "theme.png")).convert("RGB")
          assert ImageChops.difference(before, picture).getbbox() is None, "the paused wallpaper still changes"
          counts = picture.getcolors(maxcolors=1 << 24)
          assert counts is not None
          colors = len(counts)
          spread = ImageStat.Stat(picture).stddev
          machine.log(f"wallpaper: {colors} distinct colors, per-channel stddev {spread}")
          assert colors >= 256 and max(spread) > 1, (colors, spread)
          layers = machine.succeed(user_shell("hyprctl -i 0 layers"))
          machine.log(layers)
          assert set(re.findall(r"namespace: (ely-[^,\s]+)", layers)) == {"ely-background"}

      with subtest("Fonts resolve to the design's families and ship their licenses"):
          family = TOKENS["font"]["family"]
          for pattern, expected in [("sans-serif", family["sans"]), ("sans-serif:charset=4e2d", family["cjk"]), ("monospace", family["mono"])]:
              found = machine.succeed(user_shell(f"{FC_MATCH} -f '%{{family}}' '{pattern}'"))
              machine.log(f"fc-match {pattern}: {found}")
              assert expected in found.split(","), (pattern, found)
          for package, file in FONT_LICENSES.items():
              text = machine.succeed(f"cat /run/current-system/sw/share/licenses/{package}/{file}")
              assert text.strip(), (package, file)
    '';
  }
else
  null
