# Boots ely.desktop and checks the token wiring: Hyprland options, the nine IPC targets, shortcuts, the wallpaper layer, its first appearance and its pausing, fonts and their licenses, strings and dates, and a token change applied by a system switch.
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
  tokens = lib.importJSON ../../design/tokens.json;
  # The specialisation's one changed token: a larger window rounding.
  rounder = tokens.radius.xl + 8;
in
if pkgs.stdenv.hostPlatform.isLinux then
  pkgs.testers.runNixOSTest {
    name = "theme";
    nodes.machine = {
      imports = [ desktop.node ];
      environment.systemPackages = [
        pkgs.foot
        pkgs.wf-recorder
        pkgs.ffmpeg
      ];
      # The VM has no sound card; a null sink gives the volume keys a default sink.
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
      specialisation.rounder.configuration.ely.desktop.tokens = lib.mkForce (
        lib.recursiveUpdate tokens { radius.xl = rounder; }
      );
    };
    extraPythonPackages = python: [ python.pillow ];
    testScript = ''
      import re
      from PIL import Image, ImageChops, ImageStat

      ${desktop.pythonHelpers}
      ${desktop.ipcHelpers}
      ${desktop.pointerHelpers}
      ${desktop.imageHelpers}

      TOKENS = json.load(open("${../../design/tokens.json}"))
      STRINGS = json.load(open("${../../shell/strings/zh_CN.json}"))
      ROUNDER = ${toString rounder}
      FC_MATCH = "${lib.getExe' pkgs.fontconfig "fc-match"}"
      WPCTL = "${lib.getExe' pkgs.wireplumber "wpctl"}"
      FOOT = "${lib.getExe pkgs.foot}"
      TARGETS = {"background", "bar", "launcher", "notifications", "control-center", "ai-panel", "osd", "session", "lock"}
      FONT_LICENSES = {"inter": "LICENSE.txt", "noto-fonts-cjk-sans": "LICENSE", "jetbrains-mono": "OFL.txt", "material-symbols": "LICENSE"}
      RECORDING = "/tmp/ely-theme.nut"
      QUIT_SHELL = user_shell("pkill -f '^[^ ]*/bin/quickshell( |$)'")

      ${builtins.readFile ./lib/recording.py}

      # The standard curve's progress at a fraction of its duration (motion.mjs bezier).
      def standard(x):
          x1, y1, x2, y2 = TOKENS["motion"]["curve"]["standard"]
          if x <= 0 or x >= 1:
              return min(max(x, 0), 1)
          at = lambda u, a, b: 3 * (1 - u) ** 2 * u * a + 3 * (1 - u) * u * u * b + u ** 3
          low, high = 0.0, 1.0
          for _ in range(40):
              middle = (low + high) / 2
              low, high = (middle, high) if at(middle, x1, x2) < x else (low, middle)
          return at((low + high) / 2, y1, y2)

      # W1 by D27: the shell's frame log of the first appearance, [ms, the glows' opacity, the layer's scale] per frame, lies on the standard curve over wallpaperFade and ends on its first frame at or past it; False when rule 6 of 1.8 sets it aside, a frame interval over 20 ms.
      def appearance_usable(frames, fade):
          assert frames[0] == [0, 0, 1.02], frames[:2]
          for ms, opacity, scale in frames:
              assert abs(opacity - standard(ms / fade)) <= 2e-4 and abs(scale - (1.02 - 0.02 * opacity)) <= 2e-5, (ms, opacity, scale)
          assert frames[-1][0] >= fade > frames[-2][0] and frames[-1][1:] == [1, 1], frames[-2:]
          longest = max(b[0] - a[0] for a, b in zip(frames, frames[1:]))
          machine.log(f"wallpaper appearance: longest frame interval {longest} ms, the log ends at {frames[-1][0]} ms")
          return longest <= 20

      # The recording cross-checks that a usable log was drawn: at least 2 changed frames between the first and the last, which comes by the log's end and two frames (2 × 20 ms, rule 6) after it: the screen may show the log's first and its last frame a frame late each.
      def appearance_drawn(md5, end):
          tb = re.search(r"^#tb 0: (\d+)/(\d+)$", md5, re.M)
          assert tb is not None, md5[:500]
          rows = [[field.strip() for field in line.split(",")] for line in md5.splitlines() if line.startswith("0,")]
          ms = [(int(row[2]) - int(rows[0][2])) * int(tb.group(1)) * 1000 / int(tb.group(2)) for row in rows]
          changes = [i for i in range(1, len(rows)) if rows[i][5] != rows[i - 1][5]]
          machine.log(f"wallpaper appearance: changed frames at {[round(ms[i] - ms[changes[0]], 1) for i in changes]} ms after the first")
          assert len(changes) >= 4, changes
          last = round(ms[changes[-1]] - ms[changes[0]], 1)
          assert last <= end + 40, (last, end)
          return last

      # The last visible change in the screen area box (x, y, w, h), logged beside the measured one (D27): the grain is drawn per pixel, so the area is final once the layer's scale about the screen's centre moves no pixel centre half a pixel from its final place.
      def appearance_last_change(box, center, fade):
          x1, y1, x2, y2 = TOKENS["motion"]["curve"]["standard"]
          reach = max(abs(edge + 0.5 - middle) for edge, middle in [(box[0], center[0]), (box[0] + box[2] - 1, center[0]), (box[1], center[1]), (box[1] + box[3] - 1, center[1])])
          progress = (1.02 - 1 / (1 - 0.5 / reach)) / 0.02
          at = lambda u, a, b: 3 * (1 - u) ** 2 * u * a + 3 * (1 - u) * u * u * b + u ** 3
          low, high = 0.0, 1.0
          for _ in range(60):
              u = (low + high) / 2
              low, high = (u, high) if at(u, y1, y2) < progress else (low, u)
          return round(at(high, x1, x2) * fade, 3)

      def option(name):
          reply = json.loads(machine.succeed(user_shell(f"hyprctl -i 0 -j getoption {name}")))
          machine.log(f"{name}: {reply}")
          return reply

      def gradient(*colours):
          # Hyprland prints each colour as ARGB hex without leading zeros.
          return " ".join(f"{(round(alpha * 255) << 24) | int(hex_color.lstrip('#'), 16):x}" for hex_color, alpha in colours) + " 0deg"

      # docs/design.md 2.9: leaf -> (duration token, curve token, style).
      ANIMATIONS = {
          "windowsIn": ("base", "emphasized", f"popin {round(TOKENS['motion']['scale']['window'] * 100)}%"),
          "windowsOut": ("base", "accelerate", f"popin {round(TOKENS['motion']['scale']['window'] * 100)}%"),
          "windowsMove": ("drawerIn", "drawerIn", ""),
          "workspaces": ("slow", "drawerIn", "slide"),
          "fade": ("base", "standard", ""),
          "border": ("base", "standard", ""),
          "borderangle": ("slow", "standard", "once"),
      }

      def volume(output):
          found = re.fullmatch(r"Volume: ([0-9]+\.[0-9]{2})( \[MUTED\])?\n", output)
          assert found is not None, repr(output)
          return round(float(found.group(1)) * 100), found.group(2) is not None

      def wait_volume(predicate):
          output = wait_for_output(machine, user_shell(f"{WPCTL} get-volume @DEFAULT_AUDIO_SINK@"), lambda output: predicate(*volume(output)))
          machine.log(output)

      start_all()
      wait_for_shell(machine)

      with subtest("Hyprland reads back the token values and reports no config errors"):
          assert option("decoration:rounding")["int"] == TOKENS["radius"]["xl"]
          color = TOKENS["color"]
          assert option("general:border_size")["int"] == TOKENS["border"]["width"]["window"]
          assert option("general:col.active_border")["gradient"] == gradient((color["focus"], 1), (color["focusSubtle"], 1))
          assert option("general:col.inactive_border")["gradient"] == gradient((color["border"], 1))
          for name, token in [("general:gaps_in", "gapsIn"), ("general:gaps_out", "gapsOut")]:
              sides = [int(side) for side in option(name)["css"].split()]
              assert sides and all(side == TOKENS["size"]["window"][token] for side in sides), (name, sides)
          assert option("decoration:blur:enabled")["bool"] is False
          assert option("misc:disable_hyprland_logo")["bool"] is True and option("misc:disable_splash_rendering")["bool"] is True
          assert option("misc:background_color")["int"] == 0xFF000000 | int(color["wallpaper"]["base"].lstrip("#"), 16)
          assert option("decoration:shadow:range")["int"] == TOKENS["size"]["window"]["glow"]
          assert option("decoration:shadow:offset")["vec2"] == [0, 0]
          assert option("decoration:shadow:color")["gradient"] == gradient((color["focus"], 1))
          assert option("decoration:shadow:color_inactive")["gradient"] == gradient((color["focus"], 0))
          leaves, curves = json.loads(machine.succeed(user_shell("hyprctl -i 0 -j animations")))
          machine.log(f"animations: {leaves}")
          found = {leaf["name"]: leaf for leaf in leaves}
          for name, (duration, curve, style) in ANIMATIONS.items():
              leaf = found[name]
              assert leaf["overridden"] and leaf["enabled"], leaf
              assert leaf["bezier"] == f"ely-{curve}" and leaf["style"] == style, (name, leaf)
              assert abs(leaf["speed"] - TOKENS["motion"]["duration"][duration] / 100) < 0.006, (name, leaf, duration)
          points = {bezier["name"]: [bezier["X0"], bezier["Y0"], bezier["X1"], bezier["Y1"]] for bezier in curves}
          for name, expected in TOKENS["motion"]["curve"].items():
              assert all(abs(a - b) < 0.006 for a, b in zip(points[f"ely-{name}"], expected)), (name, points.get(f"ely-{name}"), expected)
          errors = machine.succeed(user_shell("hyprctl -i 0 configerrors")).strip()
          assert errors == "", f"Hyprland config errors: {errors}"

      with subtest("The shell registers exactly the nine IPC targets of docs/design.md section 2.1"):
          shown = machine.succeed(user_shell(f"{QS} ipc show"))
          machine.log(shown)
          targets = set(re.findall(r"^target (\S+)$", shown, re.MULTILINE))
          assert targets == TARGETS, targets

      with subtest("SUPER + Space toggles the launcher through Hyprland and IPC"):
          wait_prop("false", "launcher", "shown")
          machine.send_key("meta_l-spc")
          wait_prop("true", "launcher", "shown")
          machine.send_key("meta_l-spc")
          wait_prop("false", "launcher", "shown")

      with subtest("The volume keys step the default sink by 5% and repeat while held"):
          machine.wait_until_succeeds(user_shell(f"{WPCTL} inspect @DEFAULT_AUDIO_SINK@"), timeout=60)
          machine.succeed(user_shell(f"{WPCTL} set-volume @DEFAULT_AUDIO_SINK@ 1"))
          wait_volume(lambda percent, muted: (percent, muted) == (100, False))
          machine.send_key("volumedown")
          wait_volume(lambda percent, muted: (percent, muted) == (95, False))
          machine.send_key("volumeup")
          wait_volume(lambda percent, muted: (percent, muted) == (100, False))
          machine.send_key("audiomute")
          wait_volume(lambda percent, muted: (percent, muted) == (100, True))
          machine.send_key("audiomute")
          wait_volume(lambda percent, muted: (percent, muted) == (100, False))
          # Last, so no later step depends on when the held key is released: one press is one step, so two or more mean key repeat.
          machine.send_monitor_command("sendkey volumedown 1500")
          wait_volume(lambda percent, muted: percent <= 90 and not muted)

      with subtest("The brightness keys are bound, locked and repeating (no backlight in the VM, D11)"):
          binds = json.loads(machine.succeed(user_shell("hyprctl -i 0 -j binds")))
          # hyprctl shows a Lua bind's command only as a reference, so the command is read from the config Hyprland loaded.
          config = machine.succeed("cat /home/alice/.config/hypr/hyprland.lua")
          for key, step in [("XF86MonBrightnessUp", "5%+"), ("XF86MonBrightnessDown", "5%-")]:
              found = [bind for bind in binds if bind["key"] == key]
              machine.log(f"{key}: {found}")
              assert len(found) == 1, found
              bind = found[0]
              assert bind["locked"] and bind["repeat"] and bind["dispatcher"] == "HL.Dispatcher(exec_cmd)", bind
              line = next(line for line in config.splitlines() if line.strip().startswith(f"hl.bind(\"{key}\""))
              machine.log(line)
              assert re.search(rf"/brightnessctl set {re.escape(step)} && \S+/qs ipc call osd showBrightness\"", line), line

      with subtest("Setting DND through the notifications IPC sets NotificationState.dnd"):
          wait_prop("false", "notifications", "dnd")
          ipc_void("notifications", "toggleDnd")
          wait_prop("true", "notifications", "dnd")

      with subtest("Strings reads zh_CN.json and dates come out in Chinese"):
          assert ipc("background", "text", "common.close") == STRINGS["common.close"]
          formatted = ipc("background", "formatDate", "2026-12-07T14:32:00", "common.format.date_long")
          machine.log(formatted)
          assert formatted == "12月7日 星期一", formatted

      with subtest("With the drift paused the wallpaper is a still, non-flat picture; the ely-* layers are the wallpaper and the bar"):
          # The volume OSD of the subtest before may still be leaving over the wallpaper.
          wait_for_output(machine, user_shell("hyprctl -i 0 layers"), lambda layers: "namespace: ely-osd" not in layers)
          ipc_void("background", "toggle")
          # A frame rendered before the pause may still be on screen; the next two must then be identical.
          screenshot("settle")
          before = screenshot("paused")
          machine.screenshot("theme")
          shot = Image.open(os.path.join(machine.out_dir, "theme.png")).convert("RGB")
          # Only the wallpaper inside the bar's surfaces is compared and measured: the bar's clock changes every minute.
          bar = [layer for screen in json.loads(machine.succeed(user_shell("hyprctl -i 0 -j layers"))).values() for level in screen["levels"].values() for layer in level if layer["namespace"] == "ely-bar"]
          scale = json.loads(machine.succeed(user_shell("hyprctl -i 0 -j monitors")))[0]["scale"]
          width, height = shot.width / scale, shot.height / scale
          inner = (max(l["x"] + l["w"] for l in bar if l["h"] == height and l["x"] == 0), max(l["y"] + l["h"] for l in bar if l["w"] == width and l["y"] == 0), min(l["x"] for l in bar if l["h"] == height and l["x"] > 0), min(l["y"] for l in bar if l["w"] == width and l["y"] > 0))
          wallpaper = tuple(round(edge * scale) for edge in inner)
          picture = shot.crop(wallpaper)
          assert ImageChops.difference(before.crop(wallpaper), picture).getbbox() is None, "the paused wallpaper still changes"
          counts = picture.getcolors(maxcolors=1 << 24)
          assert counts is not None
          colors = len(counts)
          spread = ImageStat.Stat(picture).stddev
          machine.log(f"wallpaper: {colors} distinct colors, per-channel stddev {spread}")
          assert colors >= 256 and max(spread) > 1, (colors, spread)
          layer_text = machine.succeed(user_shell("hyprctl -i 0 layers"))
          machine.log(layer_text)
          assert set(re.findall(r"namespace: (ely-[^,\s]+)", layer_text)) == {"ely-background", "ely-bar"}
          ipc_void("background", "toggle")

      with subtest("W1 (D27): at the shell's start the wallpaper's frame log follows motion.curve.standard over motion.duration.wallpaperFade, and the screen shows it"):
          fade = TOKENS["motion"]["duration"]["wallpaperFade"]
          screen = json.loads(machine.succeed(user_shell("hyprctl -i 0 -j monitors")))[0]
          width, height = screen["width"] / screen["scale"], screen["height"] / screen["scale"]
          # Clear of both glows wherever they drift, of the ring and of the frame: only the grain changes there, moved by the scale.
          box = (round(width * 0.05), round(height * 0.86), 2 * round(width * 0.07), 16)
          predicted = appearance_last_change(box, (width / 2, height / 2), fade)

          def run_appearance(with_recording):
              machine.succeed(QUIT_SHELL)
              machine.wait_until_fails(QUICKSHELL, timeout=60)
              cursor = machine.succeed("journalctl --no-pager -n 1 -o cat --show-cursor").splitlines()[-1].removeprefix("-- cursor: ")

              def start_shell():
                  dispatch('hl.dsp.exec_cmd("/run/current-system/sw/bin/ely-shell")')
                  machine.succeed(f"timeout 120 sh -c \"journalctl --no-pager -o cat -t ely-shell -f --after-cursor={shlex.quote(cursor)} | grep -q -m1 'first appearance ended'\"")

              md5 = record(f"{box[0]},{box[1]} {box[2]}x{box[3]}", start_shell, 0.5)["md5"] if with_recording else None
              if not with_recording:
                  start_shell()
              journal = wait_for_output(machine, f"journalctl --no-pager -o short-monotonic -t ely-shell --after-cursor={shlex.quote(cursor)} | grep -v WARN | grep -A1000 -m1 'Launching config'", lambda output: re.search(r"bar: bar on \S+ showing", output) is not None, whole=True)
              machine.log(journal)
              logged = re.search(r"first appearance ended; frames (\[.*\])$", journal, re.M)
              assert logged is not None, journal
              frames = json.loads(logged.group(1))
              # 2.6 item 5: the screen's bar grows only after its wallpaper has appeared.
              order = [line for line in journal.splitlines() if re.search(r"wallpaper on \S+ has appeared|bar: bar on \S+ showing", line)]
              assert len(order) == 2 and "has appeared" in order[0] and order[0].split(" on ")[1].split()[0] == order[1].split(" on ")[1].split()[0], order
              wait_ipc(lambda paused: paused == "", "background", "pausedScreens")
              return frames, md5

          usable, excluded = 0, 0
          # D25/D27/D28: collect 5 usable shell frame logs without wf-recorder contending for software-GL CPU (up to 30 starts).
          while usable < 5 and usable + excluded < 30:
              frames, _ = run_appearance(False)
              if appearance_usable(frames, fade):
                  usable += 1
              else:
                  excluded += 1
          assert usable == 5, f"only {usable} of {usable + excluded} logs are usable, rule 6 needs 5"
          # D27/D28: cross-check on screen only against a recorded start whose own frame log is also usable (<= 20 ms).
          drawn = None
          for cross_attempt in range(1, 16):
              cross_frames, md5 = run_appearance(True)
              assert md5 is not None
              if appearance_usable(cross_frames, fade):
                  drawn = appearance_drawn(md5, cross_frames[-1][0])
                  break
              machine.log(f"wallpaper appearance cross-check attempt {cross_attempt}: frame interval > 20 ms, retrying")
          assert drawn is not None, "no recorded wallpaper appearance had a usable (<= 20 ms) frame log in 15 attempts"
          machine.log(f"wallpaper appearance: {usable} usable logs, {excluded} excluded; cross-check last visible change {drawn} ms, predicted {predicted} ms")

      with subtest("A fullscreen window pauses the drift on its screen; it and the manual pause do not override each other"):
          screens = [monitor["name"] for monitor in json.loads(machine.succeed(user_shell("hyprctl -i 0 -j monitors")))]
          assert len(screens) == 1, screens
          screen = screens[0]
          wait_ipc(lambda paused: paused == "", "background", "pausedScreens")
          before = screenshot("before-foot")
          dispatch(f'hl.dsp.exec_cmd("{FOOT}")')
          wait_json("hyprctl -i 0 -j clients", lambda clients: [client["class"] for client in clients] == ["foot"])
          # One tiled window's border sits size.window.gapsOut inside the area the shell's layers leave free; `at` is inside the border.
          left, top, _, _ = json.loads(machine.succeed(user_shell("hyprctl -i 0 -j monitors")))[0]["reserved"]
          gaps = TOKENS["size"]["window"]["gapsOut"] + TOKENS["border"]["width"]["window"]
          window = wait_json("hyprctl -i 0 -j activewindow", lambda window: window.get("class") == "foot")
          assert window["at"] == [left + gaps, top + gaps], (window["at"], left, top)
          # After the opening animations (windowsIn, then borderangle), for docs/screenshots: the window and its border drawn and still; the shadow lies over the drifting wallpaper.
          border = TOKENS["border"]["width"]["window"]
          (x, y), (width, height) = window["at"], window["size"]
          wait_for_drawn(before, (x - border, y - border, width + 2 * border, height + 2 * border)).save(os.path.join(machine.out_dir, "window.png"))
          dispatch('hl.dsp.window.fullscreen({ action = "set" })')
          wait_ipc(lambda paused: paused == screen, "background", "pausedScreens")
          machine.log(f"paused screens with a fullscreen window: {screen}")
          ipc_void("background", "toggle")
          ipc_void("background", "toggle")
          wait_ipc(lambda paused: paused == screen, "background", "pausedScreens")
          ipc_void("background", "toggle")
          dispatch('hl.dsp.window.fullscreen({ action = "unset" })')
          wait_json("hyprctl -i 0 -j activewindow", lambda window: window["class"] == "foot" and window["fullscreen"] == 0)
          wait_ipc(lambda paused: paused == screen, "background", "pausedScreens")
          ipc_void("background", "toggle")
          wait_ipc(lambda paused: paused == "", "background", "pausedScreens")

      with subtest("Fonts resolve to the design's families and ship their licenses"):
          family = TOKENS["font"]["family"]
          for pattern, expected in [("sans-serif", family["sans"]), ("sans-serif:charset=4e2d", family["cjk"]), ("monospace", family["mono"]), (family["icon"], family["icon"])]:
              found = machine.succeed(user_shell(f"{FC_MATCH} -f '%{{family}}' '{pattern}'"))
              machine.log(f"fc-match {pattern}: {found}")
              assert expected in found.split(","), (pattern, found)
          for package, file in FONT_LICENSES.items():
              text = machine.succeed(f"cat /run/current-system/sw/share/licenses/{package}/{file}")
              assert text.strip(), (package, file)

      with subtest("A system switch to a changed token reaches Hyprland on reload and the shell on restart, without a reboot"):
          assert ipc("background", "token", "radius.xl") == str(TOKENS["radius"]["xl"])
          machine.succeed("/run/current-system/specialisation/rounder/bin/switch-to-configuration test")
          machine.succeed(user_shell("hyprctl -i 0 reload"))
          rounding = wait_json("hyprctl -i 0 -j getoption decoration:rounding", lambda option: option["int"] == ROUNDER)
          machine.log(f"decoration:rounding after the switch and reload: {rounding}")
          errors = machine.succeed(user_shell("hyprctl -i 0 configerrors")).strip()
          assert errors == "", f"Hyprland config errors: {errors}"
          machine.succeed(QUIT_SHELL)
          machine.wait_until_fails(QUICKSHELL, timeout=60)
          dispatch('hl.dsp.exec_cmd("/run/current-system/sw/bin/ely-shell")')
          wait_ipc(lambda value: value == str(ROUNDER), "background", "token", "radius.xl")
      assert_shell_kept(machine)
    '';
  }
else
  null
