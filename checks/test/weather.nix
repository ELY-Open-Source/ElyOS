# Boots ely.desktop with a loopback stub in place of Open-Meteo and checks the bar's weather item and its popout (docs/design.md section 7, weather): no location sends nothing; a location shows the stub's forecast; a failed or unanswered update shows the error under the older forecast with its time; a failure before any forecast shows the error alone; the bar keeps its gaps down to its least width and logs a narrower screen.
{ pkgs, self, ... }:
let
  desktop = import ./lib/desktop.nix {
    inherit pkgs self;
    user = "alice";
  };
  controlCenter = import ./lib/control-center.nix;
  trayTest = import ./lib/tray-test.nix { inherit pkgs; };
  shanghai = {
    latitude = 31.23041;
    longitude = 121.4737;
    name = "上海";
  };
  port = 8411;
  stubDir = "/run/ely-weather-stub";
  # Answers every GET with the forecast below, with HTTP 500 while the file fail exists in its directory, or with half the forecast and no more while the file hang exists; appends each request's path to its file requests.
  stub = pkgs.writers.writePython3 "ely-weather-stub" { flakeIgnore = [ "E501" ]; } ''
    import json
    import os
    import sys
    import time
    from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

    PORT, DIR = int(sys.argv[1]), sys.argv[2]
    REPLY = json.dumps({
        "current": {"time": "2026-12-11T14:30", "temperature_2m": 7.6, "weather_code": 3},
        "daily": {
            "time": ["2026-12-11", "2026-12-12", "2026-12-13", "2026-12-14", "2026-12-15"],
            "weather_code": [3, 61, 0, 71, 95],
            "temperature_2m_max": [9.4, 8.5, 11, 2.2, 6],
            "temperature_2m_min": [3.5, -0.4, -2.5, -6.6, 1],
        },
    }).encode()


    class Handler(BaseHTTPRequestHandler):
        def do_GET(self):
            with open(os.path.join(DIR, "requests"), "a") as log:
                log.write(self.path + "\n")
            hang = os.path.join(DIR, "hang")
            if os.path.exists(hang):
                self.send_response(200)
                self.send_header("Content-Length", str(len(REPLY)))
                self.end_headers()
                self.wfile.write(REPLY[: len(REPLY) // 2])
                self.wfile.flush()
                while os.path.exists(hang):
                    time.sleep(0.2)
                return
            failing = os.path.exists(os.path.join(DIR, "fail"))
            body = b'{"error": true, "reason": "stub failure"}' if failing else REPLY
            self.send_response(500 if failing else 200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)


    ThreadingHTTPServer(("127.0.0.1", PORT), Handler).serve_forever()
  '';
  # The delivered host keeps the defaults: Open-Meteo's address, and no location, so nothing is sent (TASKS.md D22 (10)).
  shipped = self.nixosConfigurations.vm.config.ely.desktop.weather;
in
assert shipped.endpoint == "https://api.open-meteo.com/v1/forecast";
assert shipped.location == null;
if pkgs.stdenv.hostPlatform.isLinux then
  pkgs.testers.runNixOSTest {
    name = "weather";
    nodes.machine = {
      imports = [ desktop.node ];
      ely.desktop.weather.endpoint = "http://127.0.0.1:${toString port}/v1/forecast";
      specialisation.located.configuration.ely.desktop.weather = {
        location = shanghai;
        interval = 3;
      };
      # Longer than a minute and than the 30 s deadline: a failure lands in a later minute than the answer before it, and a hung request meets its deadline first.
      specialisation.slow.configuration.ely.desktop.weather = {
        location = shanghai;
        interval = 90;
      };
      systemd.services.ely-weather-stub = {
        wantedBy = [ "multi-user.target" ];
        serviceConfig = {
          ExecStart = "${stub} ${toString port} ${stubDir}";
          RuntimeDirectory = baseNameOf stubDir;
        };
      };
    };
    testScript = ''
      ${desktop.pythonHelpers}
      ${desktop.ipcHelpers}
      ${controlCenter.pythonHelpers}

      import re
      import time

      TOKENS = json.load(open("${../../design/tokens.json}"))
      STRINGS = json.load(open("${../../shell/strings/zh_CN.json}"))
      FRAME = TOKENS["size"]["frame"]["thickness"]
      BAR_HEIGHT = TOKENS["size"]["bar"]["height"]
      GAP = TOKENS["space"]["lg"]
      TRAY_TEST = "${trayTest}"
      # The bar's least width with a battery, DND on, a folded tray, no AI and the weather icon alone (docs/design.md section 7).
      LEAST = 664
      REQUESTS = "${stubDir}/requests"
      FAIL = "${stubDir}/fail"
      HANG = "${stubDir}/hang"
      QUERY = "/v1/forecast?latitude=31.23&longitude=121.47&current=temperature_2m,weather_code&daily=weather_code,temperature_2m_max,temperature_2m_min&timezone=auto&forecast_days=5"
      WEEKDAYS = ["周一", "周二", "周三", "周四", "周五", "周六", "周日"]

      def degrees(value):
          return STRINGS["weather.temperature"].replace("{value}", str(value))

      def day_lines():
          days = [dt.date(2026, 12, 11) + dt.timedelta(days=i) for i in range(5)]
          ranges = [(4, 9), (0, 9), (-2, 11), (-7, 2), (1, 6)]
          labels = [STRINGS["weather.today"]] + [WEEKDAYS[day.weekday()] for day in days[1:]]
          return [line for label, (low, high) in zip(labels, ranges) for line in [label, STRINGS["weather.range"].replace("{low}", str(low)).replace("{high}", str(high))]]

      FORECAST = [degrees(8), STRINGS["weather.condition.overcast"], "上海"]
      UPDATED = re.compile(re.escape(STRINGS["weather.updated"]).replace(re.escape("{time}"), r"(\d{2}:\d{2})"))

      def requests():
          return machine.succeed(f"cat {REQUESTS} 2>/dev/null || true").splitlines()

      def popout_lines():
          return [line["text"] for line in bar()["popout"]["lines"]]

      def wait_bar(predicate):
          [found] = json.loads(wait_ipc(lambda output: predicate(json.loads(output)[0]), "bar", "state"))
          machine.log(f"bar: {json.dumps(found, ensure_ascii=False)}")
          return found

      ${builtins.readFile ./lib/bar-layout.py}

      def minutes(seconds):
          now = int(machine.succeed("date +%s"))
          return {machine.succeed(f"date -d @{now - back} +%H:%M").strip() for back in range(seconds + 1)}

      def pinned_open():
          click(bar()["rects"]["weather"])
          return wait_bar(lambda found: found["popout"]["item"] == "weather" and found["popout"]["shown"])

      def closed():
          machine.send_key("esc")
          wait_bar(lambda found: not found["popout"]["shown"] and found["popout"]["rect"]["height"] == 0)

      def restart_shell(specialisation):
          machine.succeed(f"{BASE}/specialisation/{specialisation}/bin/switch-to-configuration test")
          machine.succeed(user_shell("pkill -f '^[^ ]*/bin/quickshell( |$)'"))
          machine.wait_until_fails(QUICKSHELL, timeout=60)
          reply = machine.succeed(user_shell(f"hyprctl -i 0 dispatch {shlex.quote('hl.dsp.exec_cmd(\"/run/current-system/sw/bin/ely-shell\")')}")).strip()
          assert reply == "ok", reply
          # The bar grows once the wallpaper has appeared (TASKS.md T35), so a click waits for it.
          wait_for_shell(machine)
          wait_bar(lambda found: found["edge"] == BAR_HEIGHT)

      machine.start()
      machine.wait_for_unit("ely-weather-stub.service")
      wait_for_shell(machine)
      BASE = machine.succeed("readlink -f /run/current-system").strip()
      park_pointer()

      with subtest("Without a location the item and its popout show the unset state and no request goes out; hovering the item opens nothing (D26)"):
          found = wait_bar(lambda found: found["weather"] == {"glyph": "location_off", "text": ""})
          assert log_lines("weather: no location is set, nothing is asked"), log_lines("weather:")
          pointer_at(*centre(found["rects"]["weather"]))
          time.sleep((TOKENS["motion"]["duration"]["tooltipDelay"] + 500) / 1000)
          popout = bar()["popout"]
          assert (popout["shown"], popout["engaged"], popout["item"]) == (False, False, ""), popout
          pinned_open()
          assert popout_lines() == [STRINGS["weather.unset"]], popout_lines()
          closed()
          park_pointer()
          assert requests() == [], requests()
          assert log_lines("weather: request") == [], log_lines("weather:")

      with subtest("With a location the item shows the stub's temperature and icon, and the pinned popout its forecast, place and five days"):
          restart_shell("located")
          found = wait_bar(lambda found: found["weather"] == {"glyph": "cloud", "text": degrees(8)})
          sent = requests()
          assert sent and all(path == QUERY for path in sent), sent
          found = pinned_open()
          assert popout_lines() == FORECAST + day_lines(), popout_lines()
          lines = found["popout"]["lines"]
          day_x = [line["x"] for line in lines[3::2]]
          range_ends = [line["x"] + line["width"] for line in lines[4::2]]
          assert len(set(day_x)) == 1 and len(set(range_ends)) == 1, lines
          assert not any(line["truncated"] for line in lines), lines
          machine.screenshot("weather")

      with subtest("A failed update keeps the forecast and shows the error with the time the forecast arrived; the next answer clears it"):
          # An answer comes every 3 s, so the last one before the failure arrived in one of these minutes.
          answered = minutes(4)
          machine.succeed(f"touch {FAIL}")
          wait_for_output(machine, "true", lambda _: len(popout_lines()) > len(FORECAST) and popout_lines()[3] == STRINGS["weather.error"])
          lines = popout_lines()
          shown = UPDATED.fullmatch(lines[4])
          assert lines[:3] == FORECAST and shown and shown.group(1) in answered and lines[5:] == day_lines(), (lines, answered)
          assert bar()["weather"] == {"glyph": "cloud", "text": degrees(8)}, bar()["weather"]
          assert log_lines("failed with HTTP status 500"), log_lines("weather:")
          machine.succeed(f"rm {FAIL}")
          wait_for_output(machine, "true", lambda _: popout_lines() == FORECAST + day_lines())
          closed()

      with subtest("An update with no full answer fails at the next request and keeps the forecast; the log carries no coordinates"):
          machine.succeed(f"touch {HANG}")
          wait_for_output(machine, "true", lambda _: log_lines("had no answer before the next request") != [])
          found = pinned_open()
          assert popout_lines()[:4] == FORECAST + [STRINGS["weather.error"]], popout_lines()
          assert found["weather"] == {"glyph": "cloud", "text": degrees(8)}, found["weather"]
          machine.succeed(f"rm {HANG}")
          wait_for_output(machine, "true", lambda _: popout_lines() == FORECAST + day_lines())
          closed()
          assert not any("31.23" in line or "121.47" in line for line in log_lines("weather:")), log_lines("weather:")

      with subtest("With a 90 s interval a failed update shows the minute of the answer before it, not its own, and a hung request fails at its 30 s deadline"):
          park_pointer()
          restart_shell("slow")
          wait_bar(lambda found: found["weather"] == {"glyph": "cloud", "text": degrees(8)})
          answered = minutes(2)
          machine.succeed(f"touch {FAIL}")
          wait_for_output(machine, "true", lambda _: log_lines("failed with HTTP status 500") != [], timeout=150)
          failed = minutes(2)
          assert answered.isdisjoint(failed), (answered, failed)
          pinned_open()
          lines = popout_lines()
          shown = UPDATED.fullmatch(lines[4])
          assert lines[:4] == FORECAST + [STRINGS["weather.error"]] and shown and shown.group(1) in answered, (lines, answered, failed)
          closed()
          machine.succeed(f"rm {FAIL} && touch {HANG}")
          wait_for_output(machine, "true", lambda _: log_lines("had no answer in 30 s") != [], timeout=180)
          assert log_lines("had no answer before the next request") == [], log_lines("weather:")
          pinned_open()
          assert popout_lines()[:4] == FORECAST + [STRINGS["weather.error"]], popout_lines()
          closed()
          machine.succeed(f"rm {HANG}")

      with subtest("At 640 logical pixels the temperature shows beside an empty tray; with a battery and a folded tray the bar logs its least width, and at 768 it keeps every gap"):
          ipc_void("notifications", "toggleDnd")
          set_scale(2)
          found = wait_bar(lambda found: found["status"]["dnd"] is True and found["rects"]["session"]["x"] + found["rects"]["session"]["width"] <= 640)
          assert found["tray"] == [] and found["weather"]["text"] == degrees(8) and found["ai"]["label"] == STRINGS["common.ai.mode.none"], found
          check_bar(found)
          set_scale(1)
          machine.succeed("modprobe test_power")
          dispatch(f'hl.dsp.exec_cmd("{TRAY_TEST} plain")')
          wait_bar(lambda found: found["status"]["battery"]["visible"] is True and len(found["tray"]) == 1 and found["rects"]["session"]["x"] + found["rects"]["session"]["width"] > 640)
          set_scale(2)
          found = wait_bar(lambda found: found["rects"]["session"]["x"] + found["rects"]["session"]["width"] <= 640)
          machine.log(f"least width {found['least']}")
          assert abs(found["least"] - LEAST) <= 0.5, found["least"]
          assert log_lines(f"bar: {monitor()['name']} is 640 px wide, the bar needs ") != [], log_lines("bar:")
          set_scale(5 / 3)
          found = wait_bar(lambda found: found["folding"] is True and 640 < found["rects"]["session"]["x"] + found["rects"]["session"]["width"] <= 768)
          assert abs(monitor()["width"] / monitor()["scale"] - 768) <= 0.5 and found["status"]["dnd"] is True and found["status"]["battery"]["visible"] is True, (monitor(), found["status"])
          assert found["weather"]["glyph"] == "cloud", found["weather"]
          check_bar(found)
          machine.succeed("pkill -f 'ely-tray-test.py plain'")

      with subtest("A failure before any forecast shows the error alone"):
          machine.succeed(f"touch {FAIL}")
          restart_shell("located")
          wait_bar(lambda found: found["weather"] == {"glyph": "cloud_off", "text": ""})
          pinned_open()
          assert popout_lines() == [STRINGS["weather.error"]], popout_lines()
          closed()
          machine.succeed(f"rm {FAIL}")

      assert_shell_kept(machine)
    '';
  }
else
  null
