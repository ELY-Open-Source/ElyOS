# Boots ely.desktop and checks the token wiring: Hyprland options, the nine IPC targets, shortcuts, the wallpaper layer and its pausing, fonts and their licenses, strings and dates, and a token change applied by a system switch.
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
  tokens = lib.importJSON ../../design/tokens.json;
  # The specialisation's one changed token: a larger window rounding.
  rounder = tokens.radius.xl + 8;
in
if pkgs.stdenv.hostPlatform.isLinux then
  pkgs.testers.runNixOSTest {
    name = "theme";
    nodes.machine = {
      imports = [ desktop.node ];
      environment.systemPackages = [ pkgs.foot ];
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
      import json
      import re
      from PIL import Image, ImageChops, ImageStat

      ${desktop.pythonHelpers}

      TOKENS = json.load(open("${../../design/tokens.json}"))
      STRINGS = json.load(open("${../../shell/strings/zh_CN.json}"))
      ROUNDER = ${toString rounder}
      QS = "${lib.getExe' pkgs.quickshell "qs"}"
      FC_MATCH = "${lib.getExe' pkgs.fontconfig "fc-match"}"
      WPCTL = "${lib.getExe' pkgs.wireplumber "wpctl"}"
      FOOT = "${lib.getExe pkgs.foot}"
      TARGETS = {"background", "bar", "launcher", "notifications", "control-center", "ai-panel", "osd", "session", "lock"}
      FONT_LICENSES = {"inter": "LICENSE.txt", "noto-fonts-cjk-sans": "LICENSE", "jetbrains-mono": "OFL.txt", "material-symbols": "LICENSE"}

      def option(name):
          reply = json.loads(machine.succeed(user_shell(f"hyprctl -i 0 -j getoption {name}")))
          machine.log(f"{name}: {reply}")
          return reply

      def gradient(hex_color, alpha):
          return f"{round(alpha * 255):02x}{hex_color.lstrip('#').lower()} 0deg"

      def one_line(output):
          assert output.endswith("\n") and output.count("\n") == 1, repr(output)
          return output[:-1]

      # Quickshell 0.3.2 `qs ipc` exits 0 even for a missing target or function and reports it on stderr, so stderr is part of the checked output.
      def ipc_command(target, *args):
          return user_shell(" ".join([QS, "ipc", "call", target, *args]) + " 2>&1")

      def ipc_void(target, *args):
          output = machine.succeed(ipc_command(target, *args))
          assert output == "", repr(output)

      def ipc(target, *args):
          return one_line(machine.succeed(ipc_command(target, *args)))

      def wait_ipc(predicate, target, *args):
          return one_line(wait_for_output(machine, ipc_command(target, *args), lambda output: predicate(one_line(output))))

      def wait_prop(expected, target, name):
          wait_for_output(machine, user_shell(f"{QS} ipc prop get {target} {name} 2>&1"), lambda output: one_line(output) == expected)

      def wait_json(command, predicate):
          return json.loads(wait_for_output(machine, user_shell(command), lambda output: predicate(json.loads(output))))

      def dispatch(lua):
          reply = machine.succeed(user_shell(f"hyprctl -i 0 dispatch {shlex.quote(lua)}")).strip()
          assert reply == "ok", f"{lua}: {reply}"

      def volume(output):
          found = re.fullmatch(r"Volume: ([0-9]+\.[0-9]{2})( \[MUTED\])?\n", output)
          assert found is not None, repr(output)
          return round(float(found.group(1)) * 100), found.group(2) is not None

      def wait_volume(predicate):
          output = wait_for_output(machine, user_shell(f"{WPCTL} get-volume @DEFAULT_AUDIO_SINK@"), lambda output: predicate(*volume(output)))
          machine.log(output)

      def screenshot(path):
          machine.screenshot(path)
          return Image.open(path).convert("RGB")

      start_all()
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
          config = machine.succeed("cat /etc/ely/hyprland.lua")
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
          ipc_void("background", "toggle")
          # A frame rendered before the pause may still be on screen; the next two must then be identical.
          screenshot(os.path.join(os.environ["TMPDIR"], "settle.png"))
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
          assert set(re.findall(r"namespace: (ely-[^,\s]+)", layers)) == {"ely-background", "ely-bar"}
          ipc_void("background", "toggle")

      with subtest("A fullscreen window pauses the drift on its screen; it and the manual pause do not override each other"):
          screens = [monitor["name"] for monitor in json.loads(machine.succeed(user_shell("hyprctl -i 0 -j monitors")))]
          assert len(screens) == 1, screens
          screen = screens[0]
          wait_ipc(lambda paused: paused == "", "background", "pausedScreens")
          dispatch(f'hl.dsp.exec_cmd("{FOOT}")')
          wait_json("hyprctl -i 0 -j clients", lambda clients: [client["class"] for client in clients] == ["foot"])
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
          machine.succeed(user_shell("pkill -f '^[^ ]*/bin/quickshell( |$)'"))
          machine.wait_until_fails(QUICKSHELL, timeout=60)
          dispatch('hl.dsp.exec_cmd("/run/current-system/sw/bin/ely-shell")')
          wait_ipc(lambda value: value == str(ROUNDER), "background", "token", "radius.xl")
    '';
  }
else
  null
