# Boots ely.desktop with a null sink and records what it plays: the shell's notification and volume sounds and a GTK app's event are the ely-sounds files (docs/design.md section 1.11), and an event the theme lacks is the freedesktop theme's.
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
  notifications = import ./lib/notifications.nix { inherit pkgs lib; };
  sounds = import ../../design/sound.nix {
    inherit pkgs;
    tokens = lib.importJSON ../../design/tokens.json;
  };
  sink = "ely-test-sink";
  # The fallback's sound for an event ely-sounds lacks, decoded for the comparison; at the sink's own rate and one channel, so that no resampling changes it.
  fallback =
    pkgs.runCommand "ely-test-fallback-sound" { nativeBuildInputs = [ pkgs.ffmpeg-headless ]; }
      ''
        ffmpeg -i ${pkgs.sound-theme-freedesktop}/share/sounds/freedesktop/stereo/audio-channel-front-center.oga -c:a pcm_s16le -f wav $out
      '';
in
if pkgs.stdenv.hostPlatform.isLinux then
  pkgs.testers.runNixOSTest {
    name = "sounds";
    nodes.machine = {
      imports = [ desktop.node ];
      services.pipewire.extraConfig.pipewire."90-ely-test-sink"."context.objects" = [
        {
          factory = "adapter";
          args = {
            "factory.name" = "support.null-audio-sink";
            "node.name" = sink;
            "media.class" = "Audio/Sink";
            "audio.position" = "FL,FR";
          };
        }
      ];
    };
    extraPythonPackages = python: [ python.numpy ];
    testScript = ''
      import wave
      from pathlib import Path

      import numpy

      ${desktop.pythonHelpers}
      ${desktop.ipcHelpers}
      ${desktop.pointerHelpers}

      ${notifications.pythonHelpers}

      THEME = "${sounds.themeName}"
      INSTALLED = f"/run/current-system/sw/share/sounds/{THEME}"
      WPCTL = "${lib.getExe' pkgs.wireplumber "wpctl"}"
      DCONF = "${lib.getExe pkgs.dconf}"
      RATE = 48000
      # A recording is a sound when their normalised correlation reaches this; the sink's resampling and volume change it little.
      SAME = 0.95

      def samples(path):
          with wave.open(str(path)) as file:
              assert (file.getnchannels(), file.getsampwidth(), file.getframerate()) == (1, 2, RATE), path
              return numpy.frombuffer(file.readframes(file.getnframes()), dtype="<i2").astype(float)

      SOUNDS = {path.stem: samples(path) for path in Path(f"${sounds}/share/sounds/{THEME}/stereo").iterdir() if not path.is_symlink()}
      SOUNDS["audio-channel-front-center"] = samples("${fallback}")

      def similarity(recorded, sound):
          """The highest normalised correlation of sound with any stretch of recorded as long as it."""
          size = len(recorded) + len(sound)
          products = numpy.fft.irfft(numpy.fft.rfft(recorded, size) * numpy.conj(numpy.fft.rfft(sound, size)), size)[: len(recorded) - len(sound) + 1]
          power = numpy.concatenate([[0], numpy.cumsum(recorded**2)])
          energy = power[len(sound) :] - power[: len(power) - len(sound)]
          loud = energy > 0.01 * energy.max()
          return float((products[loud] / numpy.sqrt(energy[loud] * (sound**2).sum())).max())

      def played():
          """The shell's log lines about sounds, oldest first."""
          _, lines = whole_execute(machine, "journalctl --no-pager -b -o cat -t ely-shell | grep -oE '(notifications|osd): (played|canberra-gtk-play|a sound is playing|cannot start canberra).*'")
          return lines.splitlines()

      def record(name, act):
          """Records the sink while act plays a sound and returns the name of the sound that was heard."""
          path = f"/tmp/{name}.wav"
          machine.succeed(user_shell(f"systemd-run --user --unit=record-{name} --property=SuccessExitStatus=1 ${lib.getExe' pkgs.pipewire "pw-record"} -P stream.capture.sink=true --target ${sink} --channels 1 --rate {RATE} --format s16 {path}"))
          machine.wait_until_succeeds(user_shell("${lib.getExe' pkgs.pipewire "pw-link"} --links") + " | grep -q pw-record", timeout=60)
          act()
          machine.succeed(user_shell(f"systemctl --user stop record-{name}"))
          machine.copy_from_machine(path)
          recorded = samples(machine.out_dir / f"{name}.wav")
          assert abs(recorded).max() > 0, f"{name}: silence"
          scores = {sound: similarity(recorded, data) for sound, data in SOUNDS.items() if len(data) <= len(recorded)}
          best = max(scores, key=lambda sound: scores[sound])
          machine.log(f"{name}: {best} in {len(recorded) / RATE:.2f} s of sound, {json.dumps(scores)}")
          assert scores[best] >= SAME, f"{name}: no known sound, {scores}"
          return best

      def shell_plays(name, line, act):
          """The sound heard while act makes the shell log line as its next one about sounds."""
          before = played()

          def run():
              act()
              machine.wait_until_succeeds(f"test $(journalctl --no-pager -b -o cat -t ely-shell | grep -cE '(notifications|osd): (played|canberra-gtk-play|a sound is playing|cannot start canberra)') -gt {len(before)}", timeout=60)

          heard = record(name, run)
          assert played() == [*before, line], played()
          return heard

      start_all()
      wait_for_shell(machine)
      wait_for_output(machine, user_shell(f"{WPCTL} inspect @DEFAULT_AUDIO_SINK@"), lambda output: 'node.name = "${sink}"' in output)

      with subtest("The theme is installed, inherits freedesktop, and is the one GTK apps are told to use"):
          index = machine.succeed(f"cat {INSTALLED}/index.theme")
          assert f"Name={THEME}\nInherits=freedesktop\n" in index, index
          for version in ["3.0", "4.0"]:
              settings = machine.succeed(f"cat /etc/xdg/gtk-{version}/settings.ini")
              assert settings.count(f"gtk-sound-theme-name={THEME}\n") == 1, settings
          assert machine.succeed(user_shell(f"{DCONF} read /org/gnome/desktop/sound/theme-name")) == f"'{THEME}'\n"

      with subtest("A replacement that pops up again plays its own sound, one shown in its bubble plays none"):
          MESSAGE = "notifications: played --id=message-new-instant"

          def replace(notification_id, summary, *hints):
              bus_notify(summary, replaces=notification_id, hints=[("resident", "b", "true"), *hints], timeout=0)
              wait_bubbles(lambda found: len(found) == 1 and found[0]["summary"] == summary)

          def again(name, summary, hint, sound):
              shown = []
              assert shell_plays(f"{name}-first", MESSAGE, lambda: shown.append(click_resident_action("常驻通知"))) == "message-new-instant"
              wait_notif("0", "popupCount")
              assert shell_plays(name, f"notifications: played --id={sound}", lambda: replace(shown[0], summary, hint)) == sound
              close_notification(shown[0])
              wait_layers(lambda found: found == [])

          again("hinted", "指定声音", ("sound-name", "s", "dialog-question"), "dialog-question")
          again("urgent", "变为紧急", ("urgency", "y", "2"), "dialog-warning")

          kept = []
          assert shell_plays("kept", MESSAGE, lambda: kept.append(bus_notify("原气泡", timeout=0))) == "message-new-instant"

          def in_place_first():
              replace(kept[0], "就地更新", ("sound-name", "s", "dialog-error"))
              notify("--urgency=critical", "紧急")

          assert shell_plays("in-place", "notifications: played --id=dialog-warning", in_place_first) == "dialog-warning"

      with subtest("A notification plays the message sound, an urgent one the warning"):
          assert shell_plays("normal", "notifications: played --id=message-new-instant", lambda: notify("普通")) == "message-new-instant"
          assert shell_plays("critical", "notifications: played --id=dialog-warning", lambda: notify("--urgency=critical", "紧急")) == "dialog-warning"

      with subtest("The sender's hints choose the sound or none"):
          assert "sound" in json.loads(machine.succeed(user_shell("busctl --user --json=short call org.freedesktop.Notifications /org/freedesktop/Notifications org.freedesktop.Notifications GetCapabilities")))["data"][0]
          assert shell_plays("named", "notifications: played --id=dialog-question", lambda: notify("--hint=string:sound-name:dialog-question", "指定名字")) == "dialog-question"
          file = f"{INSTALLED}/stereo/complete.wav"
          assert shell_plays("file", f"notifications: played --file={file}", lambda: notify(f"--hint=string:sound-file:{file}", "指定文件")) == "complete"

          def suppressed_first():
              notify("--hint=boolean:suppress-sound:true", "不出声")
              notify("--urgency=critical", "紧急")

          assert shell_plays("suppressed", "notifications: played --id=dialog-warning", suppressed_first) == "dialog-warning"

      with subtest("Do not disturb silences ordinary notifications, not urgent ones"):
          ipc_void("notifications", "toggleDnd")

          def ordinary_first():
              notify("普通")
              notify("--urgency=critical", "紧急")

          assert shell_plays("dnd", "notifications: played --id=dialog-warning", ordinary_first) == "dialog-warning"
          ipc_void("notifications", "toggleDnd")

      with subtest("A sound that does not exist is an error in the shell's log"):
          before = played()
          notify("--hint=string:sound-file:/nonexistent.wav", "没有文件")
          machine.wait_until_succeeds("journalctl --no-pager -b -o cat -t ely-shell | grep -qE 'notifications: canberra-gtk-play --file=/nonexistent.wav exited with 1: Failed to play sound'", timeout=60)
          assert len(played()) == len(before) + 1, played()

      with subtest("A volume change plays the volume sound"):
          assert shell_plays("volume", "osd: played --id=audio-volume-change", lambda: machine.succeed(user_shell(f"{WPCTL} set-volume @DEFAULT_AUDIO_SINK@ 60%"))) == "audio-volume-change"

      with subtest("An app's event comes from the theme, and from freedesktop's when the theme lacks it"):
          assert record("app", lambda: machine.succeed(user_shell("canberra-gtk-play --id=dialog-error"))) == "dialog-error"
          assert record("fallback", lambda: machine.succeed(user_shell("canberra-gtk-play --id=audio-channel-front-center"))) == "audio-channel-front-center"

      assert_shell_kept(machine)
    '';
  }
else
  null
