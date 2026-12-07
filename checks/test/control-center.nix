# Boots ely.desktop and drives the control center (docs/design.md section 10): opening by IPC and by the bar's status area, the AI panel closing it, the volume slider by mouse, keys, mute and wpctl, the Wi-Fi tile against nmcli and a refused switch, DND, Bluetooth and brightness without devices, Tab order, Esc and clicks outside.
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
  ssid = "Ely 测试网络";
  # While this file exists polkit refuses Wi-Fi switching, so nmcli fails as with a real refusal.
  denyWifi = "/run/ely-test-deny-wifi";
in
if pkgs.stdenv.hostPlatform.isLinux then
  pkgs.testers.runNixOSTest {
    name = "control-center";
    nodes.machine = {
      imports = [ desktop.node ];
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
      from typing import Any

      ${desktop.pythonHelpers}
      ${desktop.ipcHelpers (lib.getExe' pkgs.quickshell "qs")}

      TOKENS = json.load(open("${../../design/tokens.json}"))
      STRINGS = json.load(open("${../../shell/strings/zh_CN.json}"))
      WPCTL = "${lib.getExe' pkgs.wireplumber "wpctl"}"
      NMCLI = "${lib.getExe' pkgs.networkmanager "nmcli"}"
      NOTIFY_SEND = "${lib.getExe' pkgs.libnotify "notify-send"}"
      SSID = "${ssid}"
      DENY_WIFI = "${denyWifi}"
      DISABLED = TOKENS["opacity"]["disabled"]

      def monitor():
          monitors = json.loads(machine.succeed(user_shell("hyprctl -i 0 -j monitors")))
          assert len(monitors) == 1, monitors
          return monitors[0]

      def layers(namespace):
          data = json.loads(machine.succeed(user_shell("hyprctl -i 0 -j layers")))
          return [layer for screen in data.values() for level in screen["levels"].values() for layer in level if layer["namespace"] == namespace]

      def state():
          return json.loads(ipc("control-center", "state"))

      def wait_state(predicate):
          found = json.loads(wait_ipc(lambda output: predicate(json.loads(output)), "control-center", "state"))
          machine.log(f"control center: {json.dumps(found, ensure_ascii=False)}")
          return found

      def bar():
          [found] = json.loads(ipc("bar", "state"))
          return found

      def prop(target, name):
          return one_line(machine.succeed(user_shell(qs_line("ipc", "prop", "get", "--", target, name))))

      # A real pointer: the VM's USB tablet, driven through QMP with absolute coordinates (0–0x7fff across the screen in physical pixels).
      # QMPSession.send declares its arguments as dict[str, str], but input-send-event takes a list of events.
      def send_events(events):
          qmp = machine.qmp_client
          assert qmp is not None
          arguments: Any = {"events": events}
          qmp.send("input-send-event", arguments)

      def pointer_at(x, y):
          screen = monitor()
          send_events([{"type": "abs", "data": {"axis": axis, "value": round(position * screen["scale"] / size * 0x7FFF)}} for axis, position, size in [("x", x, screen["width"]), ("y", y, screen["height"])]])

      def button(down):
          send_events([{"type": "btn", "data": {"down": down, "button": "left"}}])

      def centre(rect):
          return rect["x"] + rect["width"] / 2, rect["y"] + rect["height"] / 2

      # A rect of the control center's state, in screen logical pixels.
      def on_screen(rect):
          [layer] = layers("ely-control-center")
          return {"x": layer["x"] + rect["x"], "y": layer["y"] + rect["y"], "width": rect["width"], "height": rect["height"]}

      def click(rect):
          pointer_at(*centre(rect))
          button(True)
          button(False)

      def park_pointer():
          screen = monitor()
          pointer_at(1, screen["height"] / screen["scale"] - 1)

      def open_settled():
          ipc_void("control-center", "open")
          return wait_state(lambda found: found["open"] and found["settled"])

      def close_gone():
          ipc_void("control-center", "close")
          wait_state(lambda found: not found["shown"])
          wait_for_output(machine, "true", lambda _: layers("ely-control-center") == [])

      def volume():
          return machine.succeed(user_shell(f"{WPCTL} get-volume @DEFAULT_AUDIO_SINK@"))

      def wifi_radio():
          return machine.succeed(f"{NMCLI} radio wifi").strip()

      start_all()
      wait_for_shell(machine)
      machine.wait_until_succeeds(user_shell(f"{WPCTL} inspect @DEFAULT_AUDIO_SINK@"), timeout=60)
      park_pointer()

      with subtest("control-center open shows the ely-control-center layer and PanelState.controlCenterOpen without reserving space; close removes it"):
          reserved = monitor()["reserved"]
          assert layers("ely-control-center") == []
          open_settled()
          assert len(layers("ely-control-center")) == 1, layers("ely-control-center")
          wait_ipc(lambda open: open == "true", "bar", "controlCenterOpen")
          assert monitor()["reserved"] == reserved, (monitor()["reserved"], reserved)
          close_gone()
          wait_ipc(lambda open: open == "false", "bar", "controlCenterOpen")
          assert monitor()["reserved"] == reserved

      with subtest("A real click on the bar's status area opens the control center and another closes it"):
          status = bar()["rects"]["status"]
          click(status)
          wait_state(lambda found: found["open"] and found["settled"])
          click(status)
          wait_state(lambda found: not found["shown"])
          park_pointer()

      with subtest("The AI panel opening closes the control center; the control center opens while the AI panel is open"):
          open_settled()
          ipc_void("ai-panel", "open")
          wait_state(lambda found: not found["open"] and not found["shown"])
          wait_ipc(lambda open: open == "true", "bar", "aiPanelOpen")
          open_settled()
          assert state()["open"] is True
          close_gone()
          ipc_void("ai-panel", "close")
          wait_ipc(lambda open: open == "false", "bar", "aiPanelOpen")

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

      with subtest("Tab reaches the Wi-Fi tile, the DND tile and the volume slider in turn; Bluetooth and brightness are unavailable and skipped"):
          wait_state(lambda found: found["active"])
          seen: list[str] = []
          for _ in range(4):
              machine.send_key("tab")
              seen.append(wait_state(lambda found: found["focused"] != (seen[-1] if seen else ""))["focused"])
          assert seen == ["wifi", "dnd", "volume", "wifi"], seen

      with subtest("Left and Right on the focused volume slider step the volume by 5%"):
          for _ in range(2):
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

      with subtest("The Wi-Fi tile shows the connected network, switches the radio off and on, and follows nmcli"):
          machine.wait_until_succeeds(f"{NMCLI} -t -f GENERAL.STATE device show wlan0 | grep -q '(connected)'", timeout=120)
          connected = STRINGS["control.wifi.connected"].replace("{ssid}", SSID)
          found = wait_state(lambda found: found["tiles"]["wifi"] == {"available": True, "on": True, "glyph": "wifi", "label": STRINGS["control.wifi.label"], "detail": connected, "opacity": 1, "tooltip": ""})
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

      with subtest("The DND tile turns DND on: the bar shows its icon and a notification brings no bubble; clicking again turns it off"):
          found = state()
          assert found["tiles"]["dnd"]["detail"] == STRINGS["control.dnd.off"], found["tiles"]["dnd"]
          click(on_screen(found["rects"]["dnd"]))
          wait_state(lambda found: found["tiles"]["dnd"]["on"] is True and found["tiles"]["dnd"]["detail"] == STRINGS["control.dnd.on"])
          assert prop("notifications", "dnd") == "true"
          wait_for_output(machine, "true", lambda _: bar()["status"]["dnd"] is True)
          history = int(prop("notifications", "historyCount"))
          machine.succeed(user_shell(shlex.join([NOTIFY_SEND, "--app-name", "Ely Test", "勿扰时的通知"])))
          wait_for_output(machine, "true", lambda _: prop("notifications", "historyCount") == str(history + 1))
          assert prop("notifications", "popupCount") == "0"
          assert layers("ely-notifications") == []
          click(on_screen(found["rects"]["dnd"]))
          wait_state(lambda found: found["tiles"]["dnd"]["on"] is False)
          assert prop("notifications", "dnd") == "false"
          park_pointer()

      with subtest("Without an adapter the Bluetooth tile stays in place, dimmed, with control.bluetooth.unavailable as its state and tool tip; without a backlight the brightness row shows control.brightness.unavailable"):
          found = state()
          unavailable = STRINGS["control.bluetooth.unavailable"]
          assert found["tiles"]["bluetooth"] == {"available": False, "on": False, "glyph": "bluetooth_disabled", "label": STRINGS["control.bluetooth.label"], "detail": unavailable, "opacity": DISABLED, "tooltip": ""}, found["tiles"]["bluetooth"]
          pointer_at(*centre(on_screen(found["rects"]["bluetooth"])))
          wait_state(lambda found: found["tiles"]["bluetooth"]["tooltip"] == unavailable)
          park_pointer()
          assert found["brightness"] == {"available": False, "percent": 0, "muted": False, "glyph": "brightness_medium", "iconOpacity": DISABLED, "valueText": STRINGS["control.brightness.unavailable"], "dragging": False, "thumb": 0}, found["brightness"]

      with subtest("Esc closes the control center"):
          wait_state(lambda found: found["active"])
          machine.send_key("esc")
          wait_state(lambda found: not found["open"] and not found["shown"])

      with subtest("A click outside the drawer closes the control center"):
          found = open_settled()
          drawer = on_screen(found["rects"]["drawer"])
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
    '';
  }
else
  null
